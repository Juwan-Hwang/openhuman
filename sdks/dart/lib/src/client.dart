/// OpenHuman Dart SDK — High-level client API.
///
/// [OpenHumanClient] is the **single entry point** for the Flutter UI
/// layer. It encapsulates [OpenHumanConnection] and provides typed,
/// categorized event streams and message-sending methods.
///
/// ## Architecture
///
/// ```
/// Flutter UI
///     ↓
/// OpenHumanClient (client.dart)
///     ↓
/// OpenHumanConnection (connection.dart)
///     ↓
/// WebSocket
///     ↓
/// Rust Server
/// ```
///
/// The client layer is responsible for:
///
/// - **Connection lifecycle** — connect, disconnect, state tracking
/// - **Event dispatch** — classifying raw [OpenHumanEvent] frames into
///   typed sub-streams (`messages`, `replyAcks`, `capabilityUpdates`,
///   `toolResults`, `errors`)
/// - **Session state** — extracting `human_id` / `display_name` from
///   the `session.connected` event
/// - **Active conversations** — tracking conversation IDs seen in
///   `message.received` events
/// - **Message sending** — delegating to [OpenHumanConnection]'s
///   `sendReply()`, `updatePresence()`, `publishCapabilityManifest()`,
///   and `invokeTool()` methods
///
/// ## Wire Format
///
/// All wire format is handled by `events.dart` (via `toWireJson()`)
/// and `connection.dart` (via `_sendWire()`). This layer never
/// touches JSON encoding directly.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'attachments.dart';
import 'capabilities.dart';
import 'connection.dart';
import 'events.dart';
import 'history.dart';
import 'workspace.dart';

// ═════════════════════════════════════════════════════════════════
//  Human Identity (session state)
// ═════════════════════════════════════════════════════════════════

/// Lightweight human identity extracted from `session.connected`.
///
/// This is not the full `HumanIdentity` model from the Rust server
/// (which includes avatar, capabilities, metadata, timestamps). It
/// contains only the fields the Flutter client needs for display
/// after a WebSocket session is established.
class HumanSession {
  const HumanSession({
    required this.id,
    required this.displayName,
    this.avatarUrl,
  });

  /// The authenticated human's ID (`hum_` prefixed).
  final String id;

  /// The human's display name (shown in the UI).
  final String displayName;

  /// Their picture, when they set one: an `https://` URL or a server path
  /// (`/v1/avatars/<id>`; see [OpenHumanClient.resolveUrl]). `null` means
  /// the generated initials avatar.
  final String? avatarUrl;
}

/// A human's profile as `GET/PATCH /v1/me` and `profile.updated` carry it.
class HumanProfile {
  const HumanProfile({
    required this.id,
    required this.displayName,
    this.avatarUrl,
    this.title,
    this.bio,
  });

  final String id;
  final String displayName;
  final String? avatarUrl;
  final String? title;
  final String? bio;

  factory HumanProfile.fromJson(Map<String, dynamic> j) {
    String? s(String k) {
      final v = j[k];
      return v is String && v.isNotEmpty ? v : null;
    }

    return HumanProfile(
      id: (s('id') ?? s('human_id') ?? s('participant_id')) ?? '',
      displayName: s('display_name') ?? '',
      avatarUrl: s('avatar_url'),
      title: s('title'),
      bio: s('bio'),
    );
  }
}

/// One `profile.updated` push: someone (maybe the signed-in human) changed
/// their name or picture. [conversationId] is the room it was announced
/// in, or the human's own id on their own channel.
class ProfileUpdate {
  const ProfileUpdate(this.conversationId, this.profile);
  final String conversationId;
  final HumanProfile profile;
}

/// The server's reason in a failed request ("display_name is at most 40
/// characters."), or the error's own text when there is none.
String errorReason(Object e) {
  final text = e is HttpException ? e.message : e.toString();
  final at = text.indexOf('{');
  if (at >= 0) {
    try {
      final j = jsonDecode(text.substring(at));
      final m = j is Map ? (j['error'] is Map ? j['error']['message'] : null) : null;
      if (m is String && m.isNotEmpty) return m;
    } catch (_) {}
  }
  return text;
}

// ═════════════════════════════════════════════════════════════════
//  OpenHumanClient
// ═════════════════════════════════════════════════════════════════

/// The high-level OpenHuman client — Flutter UI's single entry point.
///
/// This class wraps [OpenHumanConnection] and provides:
///
/// - Typed event sub-streams for each event type
/// - Session state tracking (`currentHuman`)
/// - Active conversation tracking (`activeConversations`)
/// - Delegated message sending (`sendReply`, `updatePresence`,
///   `publishCapabilityManifest`, `invokeTool`)
///
/// ## Usage
///
/// ```dart
/// final client = OpenHumanClient();
///
/// // Listen to typed event streams
/// client.messages.listen((msg) {
///   print('From ${msg.senderId}: ${msg.text}');
/// });
/// client.connectionState.listen((state) {
///   if (state == ConnectionState.connected) {
///     print('Connected as ${client.currentHuman?.displayName}');
///   }
/// });
///
/// // Connect
/// await client.connect('ws://localhost:8080/ws', 'ohk_xxx');
///
/// // Send a reply
/// await client.sendReply('cnv_xxx', 'Sounds good, let me check.');
///
/// // Disconnect
/// await client.dispose();
/// ```
class OpenHumanClient {
  /// [connection] is for tests that drive the socket with a fake.
  OpenHumanClient({OpenHumanConnection? connection})
      : _connection = connection ?? OpenHumanConnection();

  // ── Underlying connection ──────────────────────────────────────

  /// The wrapped WebSocket connection.
  ///
  /// All message sending is delegated to this connection's methods.
  /// The client layer never touches the WebSocket directly.
  final OpenHumanConnection _connection;

  // ── Subscriptions ──────────────────────────────────────────────

  /// Subscription to the raw events stream from the connection.
  StreamSubscription<OpenHumanEvent>? _eventSub;

  /// Subscription to the connection state stream.
  StreamSubscription<ConnectionState>? _stateSub;

  // ── Typed event controllers (broadcast) ───────────────────────

  /// Controller for `message.received` events (typed).
  final _messagesController = StreamController<MessageReceivedData>.broadcast();

  /// Controller for `reply.delivered` events (typed).
  final _replyAcksController = StreamController<ReplyDeliveredData>.broadcast();

  /// Controller for `capability.updated` events (typed).
  final _capabilityUpdatesController =
      StreamController<CapabilityUpdatedData>.broadcast();

  /// Controller for `tool.result` events (typed).
  final _toolResultsController = StreamController<ToolResultData>.broadcast();

  /// Controller for `async.invocation.created` events (typed).
  final _asyncInvocationsController =
      StreamController<AsyncInvocationCreatedData>.broadcast();

  /// Controller for `error` events (typed).
  final _errorsController = StreamController<ErrorData>.broadcast();

  /// Controller for `profile.updated` events.
  final _profileUpdatesController = StreamController<ProfileUpdate>.broadcast();

  /// Controller for `room.dissolved` events.
  final _roomDissolvedController = StreamController<RoomDissolved>.broadcast();

  /// Controller for raw (untyped) events — passthrough.
  final _rawEventsController = StreamController<OpenHumanEvent>.broadcast();

  // ── Session state ──────────────────────────────────────────────

  /// The current human session, set when `session.connected` is received.
  ///
  /// `null` until the server sends `session.connected` after
  /// authentication.
  HumanSession? _currentHuman;
  HumanSession? get currentHuman => _currentHuman;

  // ── Active conversations ───────────────────────────────────────

  /// Set of conversation IDs seen in `message.received` events.
  ///
  /// Maintained automatically as events arrive. Useful for the UI
  /// to display a conversation list.
  final Set<String> _activeConversations = {};
  List<String> get activeConversations =>
      List.unmodifiable(_activeConversations);

  // ── HTTP (history) ─────────────────────────────────────────────

  /// Credentials kept from [connect] so history can be fetched.
  String? _apiKey;
  String? _baseUrl;

  // ═════════════════════════════════════════════════════════════
  //  Public streams
  // ═════════════════════════════════════════════════════════════

  /// Stream of connection state changes.
  ///
  /// Passthrough from [OpenHumanConnection.connectionState].
  Stream<ConnectionState> get connectionState => _connection.connectionState;

  /// The current connection state.
  ConnectionState get currentState => _connection.currentState;

  /// Stream of `message.received` events, typed as
  /// [MessageReceivedData].
  ///
  /// Emitted when `event.eventType == 'message.received'`.
  Stream<MessageReceivedData> get messages => _messagesController.stream;

  /// Stream of `reply.delivered` events, typed as
  /// [ReplyDeliveredData].
  ///
  /// Emitted when `event.eventType == 'reply.delivered'`.
  Stream<ReplyDeliveredData> get replyAcks => _replyAcksController.stream;

  /// Stream of `capability.updated` events, typed as
  /// [CapabilityUpdatedData].
  ///
  /// Emitted when `event.eventType == 'capability.updated'`.
  Stream<CapabilityUpdatedData> get capabilityUpdates =>
      _capabilityUpdatesController.stream;

  /// Stream of `tool.result` events, typed as [ToolResultData].
  ///
  /// Emitted when `event.eventType == 'tool.result'`.
  Stream<ToolResultData> get toolResults => _toolResultsController.stream;

  /// Stream of `async.invocation.created` events.
  ///
  /// Emitted when `event.eventType == 'async.invocation.created'`. The
  /// console echoes [AsyncInvocationCreatedData.invocationId] back on its
  /// `reply.send` so the reply completes that specific invocation.
  Stream<AsyncInvocationCreatedData> get asyncInvocations =>
      _asyncInvocationsController.stream;

  /// Stream of `error` events, typed as [ErrorData].
  ///
  /// Emitted when `event.eventType == 'error'`.
  Stream<ErrorData> get errors => _errorsController.stream;

  /// Stream of `profile.updated` events: a human (the signed-in one, or a
  /// member of one of their rooms) changed their name or picture.
  Stream<ProfileUpdate> get profileUpdates => _profileUpdatesController.stream;

  /// `room.dissolved`: the owner dissolved a room I was in (live, or
  /// replayed on connect when I was offline). The `room.member_left`
  /// that follows it is kept for older clients.
  Stream<RoomDissolved> get roomDissolutions => _roomDissolvedController.stream;

  /// Stream of raw, untyped [OpenHumanEvent] frames.
  ///
  /// This is a passthrough of all decoded server events. Useful for
  /// debugging or handling event types not yet covered by a typed
  /// sub-stream.
  Stream<OpenHumanEvent> get rawEvents => _rawEventsController.stream;

  // ═════════════════════════════════════════════════════════════
  //  Connection lifecycle
  // ═════════════════════════════════════════════════════════════

  /// Connect to the OpenHuman WebSocket server.
  ///
  /// Creates the underlying [OpenHumanConnection], calls
  /// `connection.connect(url, apiKey)`, and sets up event listeners.
  ///
  /// On success, the server sends a `session.connected` event which
  /// sets [currentHuman].
  Future<void> connect(String url, String apiKey, {String? deviceToken}) async {
    // Remembered so history can be fetched over HTTP: the socket carries
    // only what has not been delivered yet, so a console that wants the
    // past has to ask for it.
    _apiKey = apiKey;
    _baseUrl = _httpBaseFrom(url);

    // Set up event listeners before connecting so we don't miss
    // the `session.connected` event.
    // A second connect (the reconnect button) must not stack a second
    // listener, or every incoming message would be handled twice.
    await _eventSub?.cancel();
    await _stateSub?.cancel();
    _eventSub = _connection.events.listen(_dispatchEvent);
    _stateSub = _connection.connectionState.listen((_) {});

    await _connection.connect(url, apiKey, deviceToken: deviceToken);
  }

  /// Use the REST surface without opening the socket: for tools and tests
  /// that only need history, files or answers. [url] may be the `ws(s)://`
  /// address or the HTTP base.
  void useHttp(String url, String apiKey) {
    _apiKey = apiKey;
    _baseUrl = _httpBaseFrom(url);
  }

  /// Turn a WebSocket URL into the HTTP base it was reached through.
  ///
  /// `wss://host/ws` → `https://host`. A custom path is preserved so a
  /// deployment served from a sub-path still resolves.
  static String _httpBaseFrom(String wsUrl) {
    final uri = Uri.parse(wsUrl);
    final scheme = uri.scheme == 'wss'
        ? 'https'
        : (uri.scheme == 'ws' ? 'http' : uri.scheme);
    final path = uri.path.replaceFirst(RegExp(r'/ws/?$'), '');
    return Uri(
      scheme: scheme,
      host: uri.host,
      port: uri.hasPort ? uri.port : null,
      path: path.isEmpty ? null : path,
    ).toString();
  }

  /// Disconnect from the server.
  ///
  /// Delegates to [OpenHumanConnection.disconnect].
  Future<void> disconnect() async {
    await _connection.disconnect();
  }

  /// Reconnect now with the last address and key, skipping any backoff.
  Future<void> reconnectNow() => _connection.reconnectNow();

  // ═════════════════════════════════════════════════════════════
  //  Event dispatch
  // ═════════════════════════════════════════════════════════════

  /// Dispatch a raw [OpenHumanEvent] to the appropriate typed
  /// sub-stream.
  ///
  /// This is the central event router. It classifies by
  /// `event.eventType` and forwards the parsed payload to the
  /// corresponding typed stream controller.
  void _dispatchEvent(OpenHumanEvent event) {
    // Who I am is settled before anyone hears of the session: a listener
    // reading [currentHuman] on the raw `session.connected` must find it.
    if (event.eventType == 'session.connected') _handleSessionConnected(event);

    // Always forward to the raw events stream.
    _rawEventsController.add(event);

    // Classify by event type and dispatch to typed streams.
    switch (EventTypeX.fromWireName(event.eventType)) {
      case EventType.sessionConnected:
        break; // handled above, before the raw event went out
      case EventType.messageReceived:
        _handleMessageReceived(event);
        break;
      case EventType.replyDelivered:
        _handleReplyDelivered(event);
        break;
      case EventType.capabilityUpdated:
        _handleCapabilityUpdated(event);
        break;
      case EventType.toolResult:
        _handleToolResult(event);
        break;
      case EventType.asyncInvocationCreated:
        _handleAsyncInvocationCreated(event);
        break;
      case EventType.error:
        _handleError(event);
        break;
      case null:
        // Unknown to the typed enum — already forwarded to rawEvents.
        if (event.eventType == 'profile.updated') {
          _handleProfileUpdated(event);
        } else if (event.eventType == 'room.dissolved') {
          try {
            _roomDissolvedController.add(RoomDissolved.fromJson(
              event.data,
              conversationId: event.conversationId,
            ));
          } on Object {
            // Malformed payload — ignore.
          }
        }
        break;
    }
  }

  /// Handle `session.connected` — extract `human_id` and
  /// `display_name` into [currentHuman].
  void _handleSessionConnected(OpenHumanEvent event) {
    try {
      final data = SessionConnectedData.fromJson(event.data);
      final avatar = event.data['avatar_url'];
      _currentHuman = HumanSession(
        id: data.humanId,
        displayName: data.displayName,
        avatarUrl: avatar is String && avatar.isNotEmpty ? avatar : null,
      );
    } on Object {
      // Malformed payload — ignore. The raw event is still
      // available via [rawEvents].
    }
  }

  void _handleProfileUpdated(OpenHumanEvent event) {
    try {
      final p = HumanProfile.fromJson(event.data);
      if (p.id.isEmpty) return;
      _adoptProfile(p);
      _profileUpdatesController.add(ProfileUpdate(event.conversationId, p));
    } on Object {
      // Malformed payload — ignore.
    }
  }

  /// Keep [currentHuman] in step with the signed-in human's own profile.
  void _adoptProfile(HumanProfile p) {
    final me = _currentHuman;
    if (me == null || me.id != p.id) return;
    _currentHuman = HumanSession(
      id: p.id,
      displayName: p.displayName.isEmpty ? me.displayName : p.displayName,
      avatarUrl: p.avatarUrl,
    );
  }

  /// Handle `message.received` — parse and forward to [messages],
  /// also track the conversation ID.
  void _handleMessageReceived(OpenHumanEvent event) {
    try {
      // Inject conversation_id into the data payload so that
      // MessageReceivedData carries it for downstream consumers.
      final data = Map<String, dynamic>.from(event.data);
      data['conversation_id'] = event.conversationId;
      final parsed = MessageReceivedData.fromJson(data);
      _activeConversations.add(event.conversationId);
      _messagesController.add(parsed);
    } on Object {
      // Malformed payload — ignore.
    }
  }

  /// Handle `reply.delivered` — parse and forward to [replyAcks].
  void _handleReplyDelivered(OpenHumanEvent event) {
    try {
      final data = ReplyDeliveredData.fromJson(event.data);
      _replyAcksController.add(data);
    } on Object {
      // Malformed payload — ignore.
    }
  }

  /// Handle `capability.updated` — parse and forward to
  /// [capabilityUpdates].
  void _handleCapabilityUpdated(OpenHumanEvent event) {
    try {
      final data = CapabilityUpdatedData.fromJson(event.data);
      _capabilityUpdatesController.add(data);
    } on Object {
      // Malformed payload — ignore.
    }
  }

  /// Handle `tool.result` — parse and forward to [toolResults].
  void _handleToolResult(OpenHumanEvent event) {
    try {
      final data = ToolResultData.fromJson(event.data);
      _toolResultsController.add(data);
    } on Object {
      // Malformed payload — ignore.
    }
  }

  /// Handle `async.invocation.created` — parse and forward to
  /// [asyncInvocations].
  void _handleAsyncInvocationCreated(OpenHumanEvent event) {
    try {
      // The envelope carries the conversation id; the payload only the
      // invocation id. Merge them so consumers get both in one object.
      final data = Map<String, dynamic>.from(event.data);
      data['conversation_id'] = event.conversationId;
      final parsed = AsyncInvocationCreatedData.fromJson(data);
      _asyncInvocationsController.add(parsed);
    } on Object {
      // Malformed payload — ignore.
    }
  }

  /// Handle `error` — parse and forward to [errors].
  void _handleError(OpenHumanEvent event) {
    try {
      final data = ErrorData.fromJson(event.data);
      _errorsController.add(data);
    } on Object {
      // Malformed payload — ignore.
    }
  }

  // ═════════════════════════════════════════════════════════════
  //  Message sending (delegated to OpenHumanConnection)
  // ═════════════════════════════════════════════════════════════

  /// Send a `reply.send` message to the server.
  ///
  /// Delegates to [OpenHumanConnection.sendReply]. The server
  /// delivers the reply to the waiting SSE stream and stores it
  /// in the database. A `reply.delivered` ack event will arrive
  /// via [replyAcks].
  ///
  /// Wire format:
  /// ```json
  /// { "event_type": "reply.send", "conversation_id": "...", "text": "..." }
  /// ```
  Future<void> sendReply(
    String conversationId,
    String text, {
    String? invocationId,
  }) async {
    _connection.sendReply(conversationId, text, invocationId: invocationId);
  }

  /// Send a `presence.update` message to the server.
  ///
  /// Delegates to [OpenHumanConnection.updatePresence].
  ///
  /// Wire format:
  /// ```json
  /// { "event_type": "presence.update", "status": "online" }
  /// ```
  Future<void> updatePresence(HumanStatus status) async {
    _connection.updatePresence(status);
  }

  /// Send a `capability.manifest` message to the server.
  ///
  /// Delegates to [OpenHumanConnection.publishCapabilityManifest].
  /// This is an optional native extension — the server stores the
  /// capabilities and forwards a `capability.updated` event to the
  /// bound human's devices.
  ///
  /// Wire format:
  /// ```json
  /// {
  ///   "event_type": "capability.manifest",
  ///   "agent_id": "...",
  ///   "capabilities": [ { "id": "...", "name": "...", ... } ],
  ///   "context": { ... }
  /// }
  /// ```
  Future<void> publishCapabilityManifest({
    required String agentId,
    required List<AgentCapability> capabilities,
    AgentContext? context,
  }) async {
    _connection.publishCapabilityManifest(
      agentId: agentId,
      capabilities: capabilities,
      context: context,
    );
  }

  /// Send a `tool.invoke` message to the server.
  ///
  /// Delegates to [OpenHumanConnection.invokeTool]. The server
  /// validates the tool exists and routes the request to the
  /// agent's SSE stream. The result will arrive via [toolResults].
  ///
  /// Wire format:
  /// ```json
  /// {
  ///   "event_type": "tool.invoke",
  ///   "conversation_id": "...",
  ///   "invocation_id": "...",
  ///   "tool_id": "...",
  ///   "input": { ... }
  /// }
  /// ```
  ///
  /// Pass [invocationId] when the caller tracks the call: the result's
  /// `invocation_id` is this id, so a card waiting on it can settle.
  /// Returns the id used.
  Future<String> invokeTool(
    String conversationId,
    String toolId,
    dynamic input, {
    String? text,
    String? target,
    String? invocationId,
  }) async {
    final id = invocationId ?? 'inv_${DateTime.now().microsecondsSinceEpoch}';
    _connection.invokeTool(
      conversationId: conversationId,
      invocationId: id,
      toolId: toolId,
      input: input,
      text: text,
      target: target,
    );
    return id;
  }

  /// Send an `end.turn` message to the server.
  ///
  /// In multi-turn mode the SSE stream stays open between replies so the
  /// human can send several messages (and make several tool calls) per
  /// agent request. This method terminates the turn — the server closes
  /// the SSE stream with `finish_reason: stop` + `[DONE]`.
  ///
  /// Wire format:
  /// ```json
  /// { "event_type": "end.turn", "conversation_id": "..." }
  /// ```
  Future<void> endTurn(String conversationId) async {
    _connection.endTurn(conversationId);
  }

  // ═════════════════════════════════════════════════════════════
  //  Cleanup
  // ═════════════════════════════════════════════════════════════

  // ═════════════════════════════════════════════════════════════
  //  History
  // ═════════════════════════════════════════════════════════════

  /// The human's conversations, newest activity first.
  ///
  /// A freshly connected console has no messages: the socket backlog only
  /// carries what has not been delivered yet. Call this to populate the
  /// conversation list on startup.
  Future<List<HistoryConversation>> fetchConversations({int limit = 50}) async {
    final body = await _getJson('/v1/conversations?limit=$limit');
    final data = (body['data'] as List?) ?? const [];
    return data
        .whereType<Map<String, dynamic>>()
        .map(HistoryConversation.fromJson)
        .toList();
  }

  /// The human's discarded conversations, most recently discarded first.
  Future<List<HistoryConversation>> fetchTrash({int limit = 50}) async {
    final body = await _getJson('/v1/conversations?limit=$limit&deleted=true');
    return (body['data'] as List? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(HistoryConversation.fromJson)
        .toList();
  }

  // ══════════════════════════════════════════════════════════
  //  Rooms (group chats) — design doc §5.1 / §10.
  //  Available when the server runs with OPENHUMAN_ROOMS=1.
  // ══════════════════════════════════════════════════════════

  /// Create a room owned by the authenticated human. Returns the room
  /// object (`id`, `title`, `members`, ...).
  Future<Map<String, dynamic>> createRoom(String name) {
    return _sendJson('/v1/rooms', body: {'name': name});
  }

  /// Room detail: title, settings metadata, members with roles.
  Future<Map<String, dynamic>> getRoom(String roomId) {
    return _getJson('/v1/rooms/$roomId');
  }

  /// Mint an invite code (owner). Returns `code` + `expires_at`.
  Future<Map<String, dynamic>> mintInvite(String roomId) {
    return _sendJson('/v1/rooms/$roomId/invites');
  }

  /// Revoke a live invite code (owner).
  Future<bool> revokeInvite(String roomId, String code) {
    return _send('/v1/rooms/$roomId/invites/$code', method: 'DELETE');
  }

  /// Mint a caller key bound to this room (owner). `displayName` is what
  /// members see as the caller's stream prefix, e.g. "小明的 Claude Code".
  /// The full key is returned once (`api_key`) — store it or lose it.
  Future<Map<String, dynamic>> mintCallerKey(
    String roomId,
    String displayName,
  ) {
    return _sendJson(
      '/v1/rooms/$roomId/caller-keys',
      body: {'display_name': displayName},
    );
  }

  /// People who joined a room from their own tool (member), newest first. Each entry has
  /// `target` (pass it to [invokeTool] in a room), `display_name`,
  /// `session`, `tools` (names its last request declared) and `live`
  /// (false between two segments; a call made then runs on its next
  /// request).
  Future<List<Map<String, dynamic>>> listRoomCallers(String roomId) async {
    final res = await _getJson('/v1/rooms/$roomId/callers');
    return (res['callers'] as List? ?? const [])
        .whereType<Map<String, dynamic>>()
        .toList();
  }

  /// Room settings (owner): idle release seconds and segmentation knobs.
  /// Omitted fields keep their current values.
  Future<bool> updateRoomSettings(
    String roomId, {
    int? idleSecs,
    bool? segmented,
    int? segmentQuietSecs,
    int? segmentMaxSecs,
  }) {
    final body = <String, dynamic>{
      if (idleSecs != null) 'room_idle_secs': idleSecs,
      if (segmented != null) 'room_segmented': segmented,
      if (segmentQuietSecs != null) 'room_segment_quiet_secs': segmentQuietSecs,
      if (segmentMaxSecs != null) 'room_segment_max_secs': segmentMaxSecs,
    };
    return _send('/v1/rooms/$roomId', method: 'PATCH', body: body);
  }

  /// Room message log since a watermark (member). `afterSeq` pages.
  Future<Map<String, dynamic>> fetchRoomMessages(
    String roomId, {
    int? afterSeq,
    int? limit,
  }) {
    final q = [
      if (afterSeq != null) 'after_seq=$afterSeq',
      if (limit != null) 'limit=$limit',
    ].join('&');
    return _getJson('/v1/rooms/$roomId/messages${q.isEmpty ? '' : '?$q'}');
  }

  /// Room messages after [afterSeq] (oldest first), parsed. Used to fill
  /// in what a dropped socket missed: `GET /v1/rooms/:id/messages?after_seq=`.
  Future<List<HistoryMessage>> fetchRoomMessagesSince(
    String roomId, {
    int afterSeq = 0,
    int limit = 200,
  }) async {
    final body =
        await fetchRoomMessages(roomId, afterSeq: afterSeq, limit: limit);
    final rows = (body['messages'] as List?) ?? const [];
    final out = [
      for (final r in rows.whereType<Map<String, dynamic>>())
        HistoryMessage.fromRoomJson(r, roomId: roomId),
    ];
    out.sort((a, b) => (a.roomSeq ?? 0).compareTo(b.roomSeq ?? 0));
    return out;
  }

  /// Post a message into a room (member): words, files already uploaded
  /// to `/v1/files` (at most 10), or both — text may be empty when files
  /// are attached. `POST /v1/rooms/:id/messages`; returns the stored
  /// message (`id`, `room_seq`, `metadata.attachments`, …). Throws with
  /// the server's reason when refused (`not_a_member`, `bad_attachment`).
  Future<Map<String, dynamic>> postRoomMessage(
    String roomId, {
    String text = '',
    List<String> fileIds = const [],
  }) {
    return _sendJson(
      '/v1/rooms/$roomId/messages',
      body: {
        'text': text,
        if (fileIds.isNotEmpty) 'file_ids': fileIds,
      },
    );
  }

  /// Rename an agent.
  ///
  /// The name the seed data or the issuing tool chose is rarely what the
  /// human calls it. Scoped server-side to the agent this key was issued
  /// under, so it cannot rename another agent's.
  Future<bool> renameAgent(String agentId, String name) async {
    return _send('/v1/agents/$agentId', method: 'PATCH', body: {'name': name});
  }

  /// Move a conversation to the trash. It stays restorable.
  Future<bool> deleteConversation(String conversationId) async {
    return _send('/v1/conversations/$conversationId', method: 'DELETE');
  }

  /// Keep a conversation. Messages are not stored on the server by
  /// default (the caller's transcript is the record); this writes the
  /// conversation's messages to the database so they survive a restart.
  Future<bool> saveConversation(String conversationId) async {
    return _send('/v1/conversations/$conversationId/save', method: 'POST');
  }

  /// Take a conversation back out of the trash.
  Future<bool> restoreConversation(String conversationId) async {
    return _send('/v1/conversations/$conversationId/restore', method: 'POST');
  }

  /// Destroy a conversation for good. Not reversible.
  Future<bool> deleteConversationPermanently(String conversationId) async {
    return _send(
      '/v1/conversations/$conversationId/permanent',
      method: 'DELETE',
    );
  }

  /// A conversation's messages, oldest first.
  ///
  /// [limit] caps how many of the most recent messages come back.
  Future<List<HistoryMessage>> fetchMessages(
    String conversationId, {
    int limit = 100,
  }) async {
    final body = await _getJson(
      '/v1/conversations/$conversationId/messages?limit=$limit',
    );
    final data = (body['data'] as List?) ?? const [];
    return data
        .whereType<Map<String, dynamic>>()
        .map(HistoryMessage.fromJson)
        .toList();
  }

  /// How long a history request may take before it is abandoned.
  ///
  /// Generous on purpose: history is fetched in the background and never
  /// blocks the UI, so waiting beats giving up on a slow link — the
  /// console keeps working either way and retries on the next connection.
  static const Duration _httpTimeout = Duration(seconds: 30);

  /// Send a request that is not a plain GET.
  ///
  /// Returns false rather than throwing for a failed rename or delete:
  /// the caller is a button handler, and a 404 on someone else's
  /// conversation is a result to show, not an exception to unwind.
  Future<bool> _send(
    String path, {
    required String method,
    Map<String, dynamic>? body,
  }) async {
    final base = _baseUrl;
    final key = _apiKey;
    if (base == null || key == null) return false;

    final client = HttpClient();
    try {
      final request = await client
          .openUrl(method, Uri.parse('$base$path'))
          .timeout(_httpTimeout);
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $key');
      if (body != null) {
        request.headers.contentType = ContentType.json;
        request.write(jsonEncode(body));
      }

      final response = await request.close().timeout(_httpTimeout);
      await response.drain<void>().timeout(_httpTimeout);
      return response.statusCode >= 200 && response.statusCode < 300;
    } catch (e) {
      print('[OpenHuman] $method $path failed: $e');
      return false;
    } finally {
      client.close(force: true);
    }
  }

  Future<Map<String, dynamic>> _getJson(String path) async {
    final base = _baseUrl;
    final key = _apiKey;
    if (base == null || key == null) {
      throw StateError('fetch called before connect()');
    }

    final client = HttpClient();
    try {
      // Bounded: a request that never completes would leave the caller
      // waiting forever with no error to report, and the caller is the
      // thing that decides whether history ever appears.
      final request =
          await client.getUrl(Uri.parse('$base$path')).timeout(_httpTimeout);
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $key');
      request.headers.contentType = ContentType.json;
      final response = await request.close().timeout(_httpTimeout);
      final text =
          await response.transform(utf8.decoder).join().timeout(_httpTimeout);
      if (response.statusCode != HttpStatus.ok) {
        throw HttpException(
          'GET $path failed with ${response.statusCode}: $text',
          uri: Uri.parse('$base$path'),
        );
      }
      final decoded = jsonDecode(text);
      return decoded is Map<String, dynamic>
          ? decoded
          : <String, dynamic>{'data': decoded};
    } finally {
      client.close(force: true);
    }
  }

  /// POST/PATCH with a JSON body that returns a decoded JSON object.
  Future<Map<String, dynamic>> _sendJson(
    String path, {
    String method = 'POST',
    Map<String, dynamic>? body,
  }) async {
    final base = _baseUrl;
    final key = _apiKey;
    if (base == null || key == null) {
      throw StateError('fetch called before connect()');
    }

    final client = HttpClient();
    try {
      final request = await client
          .openUrl(method, Uri.parse('$base$path'))
          .timeout(_httpTimeout);
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $key');
      request.headers.contentType = ContentType.json;
      if (body != null) {
        request.write(jsonEncode(body));
      }
      final response = await request.close().timeout(_httpTimeout);
      final text =
          await response.transform(utf8.decoder).join().timeout(_httpTimeout);
      if (response.statusCode >= 400) {
        throw HttpException(
          '$method $path failed with ${response.statusCode}: $text',
          uri: Uri.parse('$base$path'),
        );
      }
      final decoded = jsonDecode(text);
      return decoded is Map<String, dynamic>
          ? decoded
          : <String, dynamic>{'data': decoded};
    } finally {
      client.close(force: true);
    }
  }

  // ═══════════════════════════════════════════════════════════════
  //  Answers with files, the files library, invites, the model name
  // ═══════════════════════════════════════════════════════════════

  /// Answer a conversation through `POST /v1/seat/reply`: text plus any
  /// files, checked by the server against the conversation's API task
  /// (a malformed answer comes back refused, with the reason, instead of
  /// reaching the person who asked). Closes the turn by default — a task
  /// is one request, one answer.
  Future<AnswerResult> answer(
    String conversationId, {
    String text = '',
    List<ReplyAttachment> attachments = const [],
    bool endTurn = true,
    String? invocationId,
    List<String> fileIds = const [],
    void Function(int sent, int total)? onProgress,
  }) async {
    final r = await _request(
      'POST',
      '/v1/seat/reply',
      json: {
        'conversation_id': conversationId,
        'text': text,
        'end_turn': endTurn,
        if (invocationId != null) 'invocation_id': invocationId,
        if (attachments.isNotEmpty)
          'attachments': [for (final a in attachments) a.toJson()],
        if (fileIds.isNotEmpty) 'file_ids': fileIds,
      },
      timeout: const Duration(minutes: 5),
      onProgress: onProgress,
    );
    final body = _decodeObject(r.$2);
    if (r.$1 >= 200 && r.$1 < 300) return AnswerResult.fromJson(body);
    return AnswerResult.refused(body);
  }

  // ── The signed-in human's own profile ─────────────────────────

  /// An absolute URL for [url]: server paths (`/v1/avatars/…`) are
  /// resolved against the server this client talks to.
  String? resolveUrl(String? url) {
    if (url == null || url.isEmpty) return null;
    if (url.startsWith('/')) {
      final base = _baseUrl;
      return base == null ? null : '$base$url';
    }
    return url;
  }

  /// `GET /v1/me`.
  Future<HumanProfile> getMe() async {
    final p = HumanProfile.fromJson(await _getJson('/v1/me'));
    _adoptProfile(p);
    return p;
  }

  /// `PATCH /v1/me`: change what is given; `clearAvatar` goes back to the
  /// initials avatar. Throws with the server's reason when refused (see
  /// [errorReason]).
  Future<HumanProfile> updateMe({
    String? displayName,
    String? title,
    String? bio,
    String? avatarUrl,
    bool clearAvatar = false,
  }) async {
    final p = HumanProfile.fromJson(
      await _sendJson('/v1/me', method: 'PATCH', body: {
        if (displayName != null) 'display_name': displayName,
        if (title != null) 'title': title,
        if (bio != null) 'bio': bio,
        if (avatarUrl != null) 'avatar_url': avatarUrl,
        if (clearAvatar) 'avatar_url': null,
      }),
    );
    _adoptProfile(p);
    return p;
  }

  /// `POST /v1/me/avatar`: the image bytes (PNG, JPEG, GIF or WebP, at
  /// most 1 MiB). Returns the profile with its new `avatarUrl`.
  Future<HumanProfile> uploadAvatar(Uint8List bytes, {String? mime}) async {
    final r = await _request(
      'POST',
      '/v1/me/avatar',
      body: bytes,
      contentType: mime ?? 'application/octet-stream',
      timeout: const Duration(minutes: 2),
    );
    if (r.$1 >= 400) {
      throw HttpException(
        'POST /v1/me/avatar failed with ${r.$1}: ${utf8.decode(r.$2, allowMalformed: true)}',
      );
    }
    final p = HumanProfile.fromJson(_decodeObject(r.$2));
    _adoptProfile(p);
    return p;
  }

  /// `DELETE /v1/me/avatar`.
  Future<HumanProfile> deleteAvatar() async {
    final p = HumanProfile.fromJson(
      await _sendJson('/v1/me/avatar', method: 'DELETE'),
    );
    _adoptProfile(p);
    return p;
  }

  /// The files this key owns: uploads and the outputs it answered with.
  Future<List<StoredFileInfo>> listFiles() async {
    final j = await _getJson('/v1/files');
    return ((j['data'] as List?) ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(StoredFileInfo.fromJson)
        .toList();
  }

  /// One file's metadata.
  Future<StoredFileInfo> fileInfo(String fileId) async =>
      StoredFileInfo.fromJson(await _getJson('/v1/files/$fileId'));

  /// One file's bytes.
  Future<Uint8List> fileContent(String fileId) async {
    final r = await _request('GET', '/v1/files/$fileId/content');
    if (r.$1 != 200) {
      throw HttpException('GET /v1/files/$fileId/content failed with ${r.$1}');
    }
    return r.$2;
  }

  /// Upload a file (`POST /v1/files`, multipart).
  Future<StoredFileInfo> uploadFile(
    String filename,
    Uint8List bytes, {
    String purpose = 'user_data',
    String? mime,
    void Function(int sent, int total)? onProgress,
  }) async {
    final boundary = 'oh${DateTime.now().microsecondsSinceEpoch}';
    final b = BytesBuilder()
      ..add(
        utf8.encode(
          '--$boundary\r\n'
          'Content-Disposition: form-data; name="purpose"\r\n\r\n'
          '$purpose\r\n'
          '--$boundary\r\n'
          'Content-Disposition: form-data; name="file"; filename="$filename"\r\n'
          'Content-Type: ${mime ?? 'application/octet-stream'}\r\n\r\n',
        ),
      )
      ..add(bytes)
      ..add(utf8.encode('\r\n--$boundary--\r\n'));
    final r = await _request(
      'POST',
      '/v1/files',
      body: b.takeBytes(),
      contentType: 'multipart/form-data; boundary=$boundary',
      timeout: const Duration(minutes: 5),
      onProgress: onProgress,
    );
    final j = _decodeObject(r.$2);
    if (r.$1 >= 400) {
      throw HttpException('POST /v1/files failed with ${r.$1}: ${r.$2.length}');
    }
    return StoredFileInfo.fromJson(j);
  }

  /// Remove a file from the library.
  Future<bool> deleteFile(String fileId) =>
      _send('/v1/files/$fileId', method: 'DELETE');

  /// Join a room with an invite code (`POST /v1/invites/{code}/accept`).
  /// Returns the room.
  Future<Map<String, dynamic>> acceptInvite(String code) =>
      _sendJson('/v1/invites/${Uri.encodeComponent(code.trim())}/accept');

  /// Leave a room.
  Future<bool> leaveRoom(String roomId) =>
      _send('/v1/rooms/$roomId/leave', method: 'POST');

  /// Remove a member from a room (owner only).
  Future<bool> removeRoomMember(String roomId, String participantId) =>
      _send('/v1/rooms/$roomId/members/$participantId', method: 'DELETE');

  /// Remove someone who joined a room from their own tool (owner only):
  /// their room caller key is revoked and their stream cut. [keyId] is
  /// the `key_id` from [listRoomCallers]. The room hears
  /// `room.member_left` with `participant_id` = [keyId].
  Future<bool> removeRoomCaller(String roomId, String keyId) => _send(
        '/v1/rooms/$roomId/caller-keys/${Uri.encodeComponent(keyId)}',
        method: 'DELETE',
      );

  /// The model name callers use, and whether it is pinned.
  Future<ModelName> modelName() async {
    try {
      final j = await _getJson('/v1/seat/model-name');
      return ModelName(
        name: j['model'] as String? ?? 'openhuman-human',
        locked: j['locked'] == true,
      );
    } catch (_) {
      // Keys without the responder scope cannot read it there; the
      // public model list says the same name.
      final j = await _getJson('/v1/models');
      final data = (j['data'] as List?) ?? const [];
      final first = data.isEmpty ? null : data.first;
      return ModelName(
        name:
            (first is Map ? first['id'] as String? : null) ?? 'openhuman-human',
      );
    }
  }

  /// Rename the model callers use. Returns the name now in effect, or
  /// throws with the server's reason (invalid, or pinned by the owner).
  Future<String> setModelName(String name) async {
    final j = await _sendJson('/v1/seat/model-name', body: {'name': name});
    return j['model'] as String? ?? name;
  }

  /// The people who hold a caller key from this seat, oldest first.
  Future<List<CallerKey>> callerKeys() async {
    final j = await _getJson('/v1/seat/caller-keys');
    final data = (j['data'] as List?) ?? const [];
    return [
      for (final e in data)
        if (e is Map<String, dynamic>) CallerKey.fromJson(e),
    ];
  }

  /// What the server last saw a conversation's caller send: the client it
  /// runs in (`workbuddy`, `cursor`, …), its tool list and context. `null`
  /// when the server holds nothing for it yet.
  Future<Map<String, dynamic>?> conversationContext(
    String conversationId,
  ) async {
    try {
      return await _getJson(
        '/v1/seat/capabilities?view=full&conversation_id='
        '${Uri.encodeQueryComponent(conversationId)}',
      );
    } catch (_) {
      return null;
    }
  }

  /// Make a key for one person. The raw key is on the result only now.
  Future<CallerKey> createCallerKey(String name) async {
    final j = await _sendJson('/v1/seat/caller-keys', body: {'name': name});
    return CallerKey.fromJson(j);
  }

  /// Revoke one person's key; their past conversations stay.
  Future<bool> revokeCallerKey(String keyId) =>
      _send('/v1/seat/caller-keys/$keyId', method: 'DELETE');

  Map<String, dynamic> _decodeObject(Uint8List bytes) {
    try {
      final v = jsonDecode(utf8.decode(bytes));
      return v is Map<String, dynamic> ? v : <String, dynamic>{'data': v};
    } catch (_) {
      return <String, dynamic>{};
    }
  }

  /// One HTTP exchange: (status, body bytes).
  Future<(int, Uint8List)> _request(
    String method,
    String path, {
    Map<String, dynamic>? json,
    Uint8List? body,
    String? contentType,
    Duration timeout = _httpTimeout,
    void Function(int sent, int total)? onProgress,
  }) async {
    final base = _baseUrl;
    final key = _apiKey;
    if (base == null || key == null) {
      throw StateError('fetch called before connect()');
    }
    final client = HttpClient();
    try {
      final request = await client
          .openUrl(method, Uri.parse('$base$path'))
          .timeout(timeout);
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $key');
      Uint8List? payload;
      if (json != null) {
        request.headers.contentType = ContentType.json;
        payload = utf8.encode(jsonEncode(json));
      } else if (body != null) {
        request.headers.set(
          HttpHeaders.contentTypeHeader,
          contentType ?? 'application/octet-stream',
        );
        payload = body;
      }
      if (payload != null) {
        if (onProgress == null) {
          request.add(payload);
        } else {
          // In slices, flushed one at a time, so the caller can show how
          // far the upload got.
          request.contentLength = payload.length;
          const slice = 64 * 1024;
          onProgress(0, payload.length);
          for (var i = 0; i < payload.length; i += slice) {
            final end = i + slice < payload.length ? i + slice : payload.length;
            request.add(Uint8List.sublistView(payload, i, end));
            await request.flush().timeout(timeout);
            onProgress(end, payload.length);
          }
        }
      }
      final response = await request.close().timeout(timeout);
      final out = BytesBuilder(copy: false);
      await for (final chunk in response.timeout(timeout)) {
        out.add(chunk);
      }
      return (response.statusCode, out.takeBytes());
    } finally {
      client.close(force: true);
    }
  }

  /// Release all resources.
  ///
  /// Cancels all subscriptions, closes all stream controllers,
  /// and disposes the underlying connection.
  void dispose() {
    _eventSub?.cancel();
    _eventSub = null;
    _stateSub?.cancel();
    _stateSub = null;

    _messagesController.close();
    _replyAcksController.close();
    _capabilityUpdatesController.close();
    _toolResultsController.close();
    _asyncInvocationsController.close();
    _errorsController.close();
    _rawEventsController.close();
    _profileUpdatesController.close();
    _roomDissolvedController.close();

    _connection.dispose();
  }
}

/// OpenHuman Dart SDK — WebSocket connection layer.
///
/// This file implements the WebSocket lifecycle, authentication,
/// event receiving, and client message sending for the OpenHuman
/// realtime protocol.
///
/// Aligned with the Rust server WebSocket handler:
///
///   - `server/src/ws/handler.rs`   — connection lifecycle, auth, message loop
///   - `server/src/ws/protocol.rs`   — ClientMessage tagged union, Event envelope
///
/// and the protocol specification:
///
///   - `protocol/internal-model/event.md` — event envelope, delivery semantics
///
/// # Connection Lifecycle (from handler.rs)
///
/// 1. **Connect** — client opens `ws://host/ws?api_key=ohk_xxx`
/// 2. **Authenticate** — server resolves the API key → `AuthPrincipal`
/// 3. **Connected** — server sends `session.connected` event
/// 4. **Drain pending** — all `Pending` messages pushed to the client
/// 5. **Message loop** — server pushes events; client sends messages
/// 6. **Disconnect** — unregister; connection closed
///
/// # Auto-Reconnect
///
/// On unexpected disconnect, the connection automatically retries with
/// exponential backoff: 1s, 2s, 4s, 8s, 16s, ... capped at 30s. The
/// backoff only starts over once a connection has stayed up for 10s, so a
/// link that keeps dropping right after connecting is not hammered.
///
/// There is only ever one socket: each attempt closes the previous one,
/// and callbacks of a replaced socket are ignored.
///
/// # Authentication
///
/// The server expects the API key as a query parameter:
/// ```
/// GET /ws?api_key=ohk_xxx
/// ```
/// The key can also be passed as `?token=...` or `?authorization=...`
/// (with or without `Bearer ` prefix), but `api_key` is the canonical form.
library;

import 'dart:async';
import 'dart:convert';

import 'capabilities.dart';
import 'events.dart';
import 'ws_transport.dart';

export 'ws_transport.dart' show WsTransport, WsConnector;

// ═════════════════════════════════════════════════════════════════
//  Constants
// ═════════════════════════════════════════════════════════════════

/// Exponential backoff sequence in seconds: 1, 2, 4, 8, 16, 30, 30, ...
const List<int> _backoffSeconds = [1, 2, 4, 8, 16, 30];

/// Maximum reconnect delay in seconds.
const int _maxBackoffSeconds = 30;

/// How long to wait for `session.connected` before treating the
/// handshake as failed.
///
/// A socket can be accepted and then go quiet — an intermediary holding
/// the connection open without the server ever seeing it. In that case
/// there is no error and no stream completion, so nothing would ever
/// trigger a retry: the state sits at `connecting` indefinitely. The
/// only way out is to give the handshake a deadline.
const Duration _handshakeTimeout = Duration(seconds: 25);

/// A connection that stays up this long counts as healthy: the next drop
/// starts the backoff over at 1s.
const Duration _stableAfter = Duration(seconds: 10);

/// An attempt younger than this is not restarted by [OpenHumanConnection.reconnectNow].
const Duration _freshAttempt = Duration(seconds: 5);

// ═════════════════════════════════════════════════════════════════
//  OpenHumanConnection
// ═════════════════════════════════════════════════════════════════

/// Manages a single WebSocket connection to the OpenHuman server.
///
/// This class is the transport layer between the Dart SDK and the
/// Rust server's `/ws` endpoint. It handles:
///
/// - **Lifecycle**: connect, disconnect, auto-reconnect with backoff
/// - **Authentication**: API key via query parameter
/// - **Receiving events**: `Stream<OpenHumanEvent>` from server JSON
/// - **Sending messages**: `reply.send`, `presence.update`,
///   `capability.manifest`, `tool.invoke`
/// - **Connection state**: `Stream<ConnectionState>` for UI binding
///
/// ## Usage
///
/// ```dart
/// final conn = OpenHumanConnection();
/// conn.connectionState.listen((state) {
///   print('Connection: $state');
/// });
/// conn.events.listen((event) {
///   print('Event: ${event.eventType}');
/// });
/// await conn.connect('ws://localhost:8080/ws', 'ohk_xxx');
/// ```
///
/// ## Wire Format
///
/// ### Server → Client (events)
///
/// The server sends JSON text frames using the `OpenHumanEvent`
/// envelope:
/// ```json
/// {
///   "event_id": "evt_0189abc",
///   "event_type": "message.received",
///   "conversation_id": "cnv_xxx",
///   "timestamp": "2025-01-15T09:28:00.123Z",
///   "data": { ... }
/// }
/// ```
///
/// Each frame is decoded via `OpenHumanEvent.fromJson()`.
///
/// ### Client → Server (messages)
///
/// The client sends JSON text frames using the `ClientMessage`
/// tagged union with `event_type` discriminator:
/// ```json
/// { "event_type": "reply.send", "conversation_id": "...", "text": "..." }
/// ```
///
/// Each message uses the corresponding `toWireJson()` method from
/// `events.dart`.
class OpenHumanConnection {
  /// [connector] opens the socket; tests pass a fake. [stableAfter] is how
  /// long a connection must stay up before the backoff starts over.
  OpenHumanConnection({
    WsConnector? connector,
    this.stableAfter = _stableAfter,
  }) : _connector = connector ?? connectWebSocket;

  final WsConnector _connector;

  /// How long a connection has to stay up before a later drop is treated
  /// as a fresh problem (backoff from 1s again) rather than the same one.
  final Duration stableAfter;

  // ── Internal state ─────────────────────────────────────────────

  /// The one socket this connection owns. There is never a second: every
  /// new attempt closes the previous one first (see [_openSocket]).
  WsTransport? _channel;
  StreamSubscription<dynamic>? _socketSub;
  Timer? _reconnectTimer;

  /// Deadline for the current handshake — see [_handshakeTimeout].
  Timer? _handshakeTimer;

  /// Fires once the current connection has been up for [stableAfter].
  Timer? _stableTimer;

  /// Bumped for every socket opened. Callbacks of an older socket see a
  /// different number and do nothing, so a socket that was replaced can
  /// never schedule a reconnect that tears down its successor.
  int _generation = 0;

  /// When the current attempt was started (for [reconnectNow]).
  DateTime? _attemptStartedAt;

  /// When the current socket reached `connected` (for the drop log).
  DateTime? _connectedAt;

  /// The URL we connected to (for reconnect).
  String? _url;

  /// The API key we connected with (for reconnect).
  String? _apiKey;

  /// Whether disconnect was user-initiated (suppresses reconnect).
  bool _userDisconnected = false;

  /// Current reconnect attempt count. Starts over only once a connection
  /// has stayed up for [stableAfter], so a link that drops every few
  /// seconds backs off instead of hammering the server once a second.
  int _reconnectAttempts = 0;

  /// Sockets opened since this object was made (diagnostics and tests).
  int get socketsOpened => _generation;

  // ── Stream controllers ─────────────────────────────────────────

  /// Controller for the public events stream.
  ///
  /// Events from the server are decoded and added to this stream.
  /// It's a broadcast stream so multiple listeners can subscribe.
  final _eventsController =
      StreamController<OpenHumanEvent>.broadcast();

  /// Controller for connection state changes.
  final _stateController =
      StreamController<ConnectionState>.broadcast();

  // ── Public API ─────────────────────────────────────────────────

  /// Stream of decoded server events.
  ///
  /// Each event is an [OpenHumanEvent] parsed from the server's JSON
  /// text frame. The stream is a broadcast stream — multiple listeners
  /// can subscribe.
  Stream<OpenHumanEvent> get events => _eventsController.stream;

  /// Stream of connection state changes.
  ///
  /// States follow the lifecycle:
  /// ```
  /// idle → connecting → connected
  ///                 ↓              ↑
  ///            reconnecting ───────┘ (auto-reconnect with backoff)
  ///                 ↓
  ///            disconnected / error
  /// ```
  ///
  /// Every arrival at `connected` (first connect and each reconnect) is a
  /// point where pushes may have been missed while no socket was open;
  /// listeners refetch what they show from there.
  Stream<ConnectionState> get connectionState => _stateController.stream;

  /// The current connection state.
  ConnectionState _currentState = ConnectionState.idle;
  ConnectionState get currentState => _currentState;

  // ── Connect / Disconnect ───────────────────────────────────────

  /// Cached device token for mobile push notifications.
  String? _deviceToken;

  /// Connect to the OpenHuman WebSocket server.
  ///
  /// Connects to [url] using [apiKey] (sent as `?api_key=...`), optionally
  /// registering [deviceToken] for push notifications.
  ///
  /// ```dart
  /// await conn.connect('ws://localhost:8080/ws', 'ohk_demo_alice_codex');
  /// ```
  ///
  /// On successful connection, the server sends a `session.connected`
  /// event which transitions the state to [ConnectionState.connected].
  ///
  /// Calling it again with the same address and key while a connection
  /// is already up or being made does nothing: two callers asking at the
  /// same moment (startup and the app coming to the foreground) get the
  /// one socket, not two racing each other. With different credentials
  /// the old socket is closed first.
  Future<void> connect(String url, String apiKey, {String? deviceToken}) async {
    final sameCreds = url == _url && apiKey == _apiKey;
    final sameToken = deviceToken == null || deviceToken == _deviceToken;
    if (sameCreds &&
        sameToken &&
        !_userDisconnected &&
        (_currentState == ConnectionState.connected ||
            _currentState == ConnectionState.connecting)) {
      return;
    }
    _url = url;
    _apiKey = apiKey;
    _deviceToken = deviceToken ?? (sameCreds ? _deviceToken : null);
    _userDisconnected = false;
    _reconnectAttempts = 0;

    await _doConnect();
  }

  /// Internal connect — closes whatever socket exists, then opens one.
  Future<void> _doConnect() async {
    assert(_url != null && _apiKey != null);
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _openSocket();
  }

  /// The single place a socket is opened.
  void _openSocket() {
    _teardownSocket();
    final gen = ++_generation;
    _attemptStartedAt = DateTime.now();
    _connectedAt = null;
    _setState(ConnectionState.connecting);

    try {
      // Build the WebSocket URI with api_key and optional device_token query parameter.
      final uri = _buildWsUri(_url!, _apiKey!, deviceToken: _deviceToken);

      final channel = _connector(uri);
      _channel = channel;

      _socketSub = channel.stream.listen(
        (data) {
          if (gen != _generation) return;
          if (data is String) {
            _handleTextFrame(data);
          }
        },
        onError: (Object error) {
          if (gen != _generation) return;
          _handleError(error);
        },
        onDone: () {
          if (gen != _generation) return;
          _handleDone(channel);
        },
        cancelOnError: true,
      );

      // The state turns `connected` on `session.connected`, not on the
      // TCP/TLS handshake; until then the handshake has a deadline.
      _startHandshakeWatchdog(gen);
    } on Object catch (e) {
      _handleError(e);
    }
  }

  /// Close the current socket (if any) and stop listening to it. Timers
  /// that belong to it go with it.
  void _teardownSocket() {
    _handshakeTimer?.cancel();
    _handshakeTimer = null;
    _stableTimer?.cancel();
    _stableTimer = null;
    final sub = _socketSub;
    _socketSub = null;
    unawaited(sub?.cancel());
    _closeChannel();
  }

  /// Arms the handshake deadline, cleared once the server confirms.
  void _startHandshakeWatchdog(int gen) {
    _handshakeTimer?.cancel();
    _handshakeTimer = Timer(_handshakeTimeout, () {
      if (gen == _generation) _onHandshakeTimeout();
    });
  }

  /// Called when `session.connected` never arrived.
  ///
  /// The socket is torn down rather than left open: a connection that
  /// looks alive but carries no traffic is worse than a closed one,
  /// because nothing downstream can tell the difference.
  void _onHandshakeTimeout() {
    if (_userDisconnected || _currentState == ConnectionState.connected) {
      return;
    }
    print('[OpenHuman WS] handshake timed out after '
        '${_handshakeTimeout.inSeconds}s — retrying');
    _handshakeTimer = null;
    _teardownSocket();
    _scheduleReconnect();
  }

  /// Drop the current socket without waiting on it.
  ///
  /// After the phone sleeps, the old TCP connection is often already dead
  /// on the far side. Waiting for its close handshake then never ends, and
  /// every reconnect queued behind it hangs on "正在重新连接" until the app
  /// is killed. So the close is sent and forgotten, with a short deadline.
  void _closeChannel() {
    final ch = _channel;
    _channel = null;
    if (ch == null) return;
    unawaited(ch
        .close()
        .timeout(const Duration(seconds: 2), onTimeout: () {})
        .catchError((Object _) {}));
  }

  /// Reconnect right away, skipping any backoff that is still counting
  /// down. Called when the app comes back to the foreground, and by the
  /// manual reconnect button.
  ///
  /// An attempt that started moments ago is left alone: closing it to
  /// open an identical one only throws away a handshake that was about to
  /// finish (the server then sees two sockets in the same second and one
  /// dying at once).
  Future<void> reconnectNow() async {
    if (_url == null || _apiKey == null) return;
    final started = _attemptStartedAt;
    if (!_userDisconnected &&
        _currentState == ConnectionState.connecting &&
        started != null &&
        DateTime.now().difference(started) < _freshAttempt) {
      return;
    }
    _userDisconnected = false;
    _reconnectAttempts = 0;
    await _doConnect();
  }

  /// Build the WebSocket URI with `api_key` and optional `device_token` query parameter.
  ///
  /// If the URL already contains query parameters, `api_key` and `device_token`
  /// are appended with `&`.
  Uri _buildWsUri(String url, String apiKey, {String? deviceToken}) {
    final base = Uri.parse(url);
    final params = Map<String, String>.from(base.queryParameters);
    params['api_key'] = apiKey;
    if (deviceToken != null && deviceToken.isNotEmpty) {
      params['device_token'] = deviceToken;
    }
    return base.replace(queryParameters: params);
  }

  /// Disconnect from the server.
  ///
  /// This is a **user-initiated disconnect** — auto-reconnect is
  /// suppressed. The [connectionState] stream emits
  /// [ConnectionState.disconnected].
  Future<void> disconnect() async {
    _userDisconnected = true;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _reconnectAttempts = 0;
    // Callbacks still in flight for the old socket must not act.
    _generation++;
    _teardownSocket();
    _setState(ConnectionState.disconnected);
  }

  // ── Frame handling ────────────────────────────────────────────

  /// Handle an incoming JSON text frame from the server.
  ///
  /// The server sends `OpenHumanEvent` envelopes as JSON text.
  /// We decode and forward to the events stream.
  void _handleTextFrame(String text) {
    print('[OpenHuman WS RECV] $text');
    try {
      final json = jsonDecode(text) as Map<String, dynamic>;

      // If we're still in `connecting` state, the first event from
      // the server is `session.connected` — transition to `connected`.
      if (_currentState == ConnectionState.connecting) {
        _handshakeTimer?.cancel();
        _handshakeTimer = null;
        _onConnected();
      }

      final event = OpenHumanEvent.fromJson(json);
      _eventsController.add(event);
    } on Object catch (e) {
      print('[OpenHuman WS JSON ERROR] $e');
      _eventsController.addError(
        FormatException('Failed to decode server event: $e', text),
      );
    }
  }

  /// The server confirmed the session.
  void _onConnected() {
    _connectedAt = DateTime.now();
    final gen = _generation;
    _stableTimer?.cancel();
    _stableTimer = Timer(stableAfter, () {
      if (gen == _generation && _currentState == ConnectionState.connected) {
        _reconnectAttempts = 0;
      }
    });
    _setState(ConnectionState.connected);
  }

  /// Handle a WebSocket error.
  void _handleError(Object error) {
    print('[OpenHuman WS ERROR] $error ${_lifetime()}');
    _teardownSocket();
    _setState(ConnectionState.error);

    if (!_userDisconnected) {
      _scheduleReconnect();
    }
  }

  /// Handle WebSocket stream completion (server or network closed it).
  void _handleDone(WsTransport channel) {
    // The close code tells a clean close (1000/1001) from a dropped link
    // (1006, or none): worth having in the log when a phone keeps
    // reconnecting.
    print('[OpenHuman WS DONE] code=${channel.closeCode} '
        'reason=${channel.closeReason} ${_lifetime()} '
        'userDisconnected=$_userDisconnected');
    if (_userDisconnected) {
      // disconnect() already set the state.
      return;
    }
    _teardownSocket();
    // Unexpected close — attempt reconnect.
    _scheduleReconnect();
  }

  String _lifetime() {
    final up = _connectedAt;
    if (up != null) {
      return 'after ${DateTime.now().difference(up).inMilliseconds}ms connected';
    }
    final started = _attemptStartedAt;
    return started == null
        ? ''
        : 'before connecting '
            '(${DateTime.now().difference(started).inMilliseconds}ms)';
  }

  // ── Auto-reconnect ────────────────────────────────────────────

  /// Schedule a reconnection attempt with exponential backoff.
  ///
  /// Backoff sequence: 1s, 2s, 4s, 8s, 16s, 30s, 30s, 30s, ...
  void _scheduleReconnect() {
    _setState(ConnectionState.reconnecting);

    final delaySeconds = _reconnectAttempts < _backoffSeconds.length
        ? _backoffSeconds[_reconnectAttempts]
        : _maxBackoffSeconds;

    _reconnectAttempts++;

    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(
      Duration(seconds: delaySeconds),
      _doReconnect,
    );
  }

  /// The delay the next reconnect will wait, in seconds (tests).
  int get nextBackoffSeconds => _reconnectAttempts < _backoffSeconds.length
      ? _backoffSeconds[_reconnectAttempts]
      : _maxBackoffSeconds;

  /// Attempt a reconnection.
  Future<void> _doReconnect() async {
    _reconnectTimer = null;
    if (_userDisconnected) return;
    await _doConnect();
  }

  // ── State management ────────────────────────────────────────────

  void _setState(ConnectionState state) {
    if (_currentState == state) return;
    _currentState = state;
    if (!_stateController.isClosed) _stateController.add(state);
  }

  // ── Send: reply.send ───────────────────────────────────────────

  /// Send a `reply.send` message to the server.
  ///
  /// This is the human's reply to an agent's message. The server
  /// delivers it to the waiting SSE stream and stores it in the
  /// database.
  ///
  /// Wire format (aligned with `protocol.rs::ClientMessage::ReplySend`):
  /// ```json
  /// {
  ///   "event_type": "reply.send",
  ///   "conversation_id": "cnv_xxx",
  ///   "text": "the reply text",
  ///   "invocation_id": "inv_xxx" // optional, async mode only
  /// }
  /// ```
  void sendReply(String conversationId, String text, {String? invocationId}) {
    _sendWire(ReplySend(
      conversationId: conversationId,
      text: text,
      invocationId: invocationId,
    ).toWireJson());
  }

  // ── Send: presence.update ──────────────────────────────────────

  /// Send a `presence.update` message to the server.
  ///
  /// Updates the human's presence status. The server logs this
  /// (and in the future will broadcast a `presence.changed` event).
  ///
  /// Wire format:
  /// ```json
  /// {
  ///   "event_type": "presence.update",
  ///   "status": "online"
  /// }
  /// ```
  void updatePresence([HumanStatus status = HumanStatus.online]) {
    _sendWire(PresenceUpdate(status: status.name).toWireJson());
  }

  // ── Send: capability.manifest ──────────────────────────────────

  /// Send a `capability.manifest` message to the server.
  ///
  /// This is an **optional native extension** — agents that connect
  /// via WS using the OpenHuman SDK can publish their tool manifest.
  /// The server stores it and forwards a `capability.updated` event
  /// to the bound human's devices.
  ///
  /// Wire format:
  /// ```json
  /// {
  ///   "event_type": "capability.manifest",
  ///   "agent_id": "agt_xxx",
  ///   "capabilities": [ { "id": "...", "name": "...", ... } ],
  ///   "context": { "agent_id": "...", "system_prompt": "...", ... }
  /// }
  /// ```
  ///
  /// The [capabilities] should be a list of [AgentCapability] objects
  /// serialized to JSON maps. The [context] is optional.
  void publishCapabilityManifest({
    required String agentId,
    required List<AgentCapability> capabilities,
    AgentContext? context,
  }) {
    final manifest = CapabilityManifest(
      agentId: agentId,
      capabilities: capabilities
          .map((c) => c.toJson())
          .toList(),
      context: context?.toJson(),
    );
    _sendWire(manifest.toWireJson());
  }

  // ── Send: tool.invoke ──────────────────────────────────────────

  /// Send a `tool.invoke` message to the server.
  ///
  /// This is an **optional native extension** — the human can request
  /// that the agent invoke one of its own tools. The server validates
  /// the tool exists and routes the request to the agent's SSE stream.
  ///
  /// Wire format:
  /// ```json
  /// {
  ///   "event_type": "tool.invoke",
  ///   "conversation_id": "cnv_xxx",
  ///   "invocation_id": "inv_xxx",
  ///   "tool_id": "github_create_issue",
  ///   "input": { "repo": "...", "title": "..." }
  /// }
  /// ```
  void invokeTool({
    required String conversationId,
    required String invocationId,
    required String toolId,
    required dynamic input,
    String? text,
    String? target,
  }) {
    _sendWire({
      ...ToolInvokeMessage(
        conversationId: conversationId,
        invocationId: invocationId,
        toolId: toolId,
        input: input,
        text: text,
      ).toWireJson(),
      // Group rooms: which caller runs it (`GET /v1/rooms/:id/callers`).
      if (target != null) 'target': target,
    });
  }

  // ── Send: end.turn ──────────────────────────────────

  /// Send an `end.turn` message to the server.
  ///
  /// Multi-turn mode: the SSE stream stays open between replies so the
  /// human can send several messages (and make several tool calls) per
  /// agent request. This terminates the turn — the server closes the
  /// waiting SSE stream with `finish_reason: stop` + `[DONE]`.
  ///
  /// Wire format:
  /// ```json
  /// { "event_type": "end.turn", "conversation_id": "cnv_xxx" }
  /// ```
  void endTurn(String conversationId) {
    _sendWire({
      'event_type': 'end.turn',
      'conversation_id': conversationId,
    });
  }

  // ── Low-level send ─────────────────────────────────────────────

  /// Send a raw JSON map to the server via the WebSocket sink.
  ///
  /// The map is encoded as a JSON text frame. This is the single
  /// point of egress for all client → server messages.
  void _sendWire(Map<String, dynamic> json) {
    final channel = _channel;
    if (channel == null || _currentState != ConnectionState.connected) {
      throw StateError(
        'Cannot send: WebSocket is not connected '
        '(current state: $_currentState)',
      );
    }
    channel.add(jsonEncode(json));
  }

  // ── Cleanup ────────────────────────────────────────────────────

  /// Release all resources.
  ///
  /// Call this when the connection is no longer needed to close
  /// the stream controllers and cancel timers.
  Future<void> dispose() async {
    await disconnect();
    await _eventsController.close();
    await _stateController.close();
  }
}

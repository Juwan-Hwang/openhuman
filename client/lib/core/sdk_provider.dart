/// Riverpod providers for the OpenHuman SDK.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:openhuman_sdk_dart/openhuman.dart' as oh;

import 'identity.dart';
import 'people.dart';
import 'room_tools.dart';
import 'tasks.dart';

// ═══════════════════════════════════════════════════════════════
//  OpenHumanClient — singleton, app-lifetime
// ═══════════════════════════════════════════════════════════════

final openHumanClientProvider = Provider<oh.OpenHumanClient>((ref) {
  final client = oh.OpenHumanClient();
  ref.onDispose(client.dispose);
  return client;
});

// ═══════════════════════════════════════════════════════════════
//  Connection state
// ═══════════════════════════════════════════════════════════════

final connectionStateProvider =
    StreamProvider<oh.ConnectionState>((ref) async* {
  final client = ref.watch(openHumanClientProvider);
  // The underlying stream is broadcast and does not replay: a UI that
  // subscribes after the socket connected would wait forever and show
  // "Not connected" while messages arrive just fine.
  yield client.currentState;
  yield* client.connectionState;
});

// ═══════════════════════════════════════════════════════════════
//  Current human identity
// ═══════════════════════════════════════════════════════════════

/// The signed-in human. Seeded from the SDK: on a first launch the
/// `session.connected` greeting arrives while the sign-in screen is up,
/// before anything that listens for it exists, so the session the SDK
/// already holds is the starting value. Kept current by the chat
/// controller (each `session.connected`) and the profile (`/v1/me`).
final currentHumanProvider = StateProvider<oh.HumanSession?>((ref) {
  return ref.read(openHumanClientProvider).currentHuman;
});

/// My participant id for every "is this me" check (owner controls, my
/// own member row, my own messages): the published identity, else the
/// session the SDK holds.
final myIdProvider = Provider<String?>((ref) {
  return ref.watch(currentHumanProvider)?.id ??
      ref.read(openHumanClientProvider).currentHuman?.id;
});

// ═══════════════════════════════════════════════════════════════
//  Active conversation ID
// ═══════════════════════════════════════════════════════════════

final activeConversationIdProvider = StateProvider<String?>((ref) {
  return null;
});

// ═══════════════════════════════════════════════════════════════
//  Active server connection configuration (URL, API Key)
// ═══════════════════════════════════════════════════════════════

class ServerConfig {
  const ServerConfig({this.serverUrl = '', this.apiKey = ''});

  final String serverUrl;
  final String apiKey;
}

final serverConfigProvider = StateProvider<ServerConfig>((ref) {
  return const ServerConfig();
});

// ═══════════════════════════════════════════════════════════════
//  Capability Cache — always-on, survives panel open/close
// ═══════════════════════════════════════════════════════════════

/// Cached capability updates — always subscribed, even when the
/// Runtime Panel is closed. This prevents missing capability events.
final capabilityCacheProvider =
    StateNotifierProvider<CapabilityCacheNotifier, oh.CapabilityUpdatedData?>(
        (ref) {
  return CapabilityCacheNotifier(ref);
});

class CapabilityCacheNotifier extends StateNotifier<oh.CapabilityUpdatedData?> {
  CapabilityCacheNotifier(this._ref) : super(null) {
    _sub = _ref.read(openHumanClientProvider).capabilityUpdates.listen((data) {
      byAgent[data.agentId] = data;
      state = data;
    });
  }

  /// Every agent's latest report, so switching conversations does not
  /// lose the one before.
  final byAgent = <String, oh.CapabilityUpdatedData>{};

  final Ref _ref;
  late final StreamSubscription _sub;

  @override
  void dispose() {
    _sub.cancel();
    super.dispose();
  }
}

// ═══════════════════════════════════════════════════════════════
//  Conversation list — tracks all conversations seen via WS
// ═══════════════════════════════════════════════════════════════

class ConversationInfo {
  ConversationInfo({
    required this.id,
    required this.agentId,
    required this.agentName,
    this.lastMessage,
    this.lastMessageTime,
    this.isGroup = false,
    this.title,
    this.memberCount,
    this.unread = 0,
    this.waiting = false,
    this.task,
    this.origin,
    this.client,
    this.lastFromMe = false,
    this.lastFailed = false,
  });

  final String id;
  final String agentId;

  /// The name the server knows the caller by — whatever their key or
  /// seat was called ("林晓的 Claude Code", "Codex"). [caller] splits it
  /// into the person and the tool.
  final String agentName;
  String? lastMessage;
  DateTime? lastMessageTime;

  /// Group room marker (§10.3).
  final bool isGroup;

  /// Room title (groups only).
  final String? title;

  /// Participant count (groups only).
  final int? memberCount;

  /// Messages that arrived while this conversation was not open.
  int unread;

  /// The newest message is theirs and nobody has answered it yet.
  bool waiting;

  /// When the conversation carries an API task: what was asked for.
  ApiTask? task;

  /// The stateful API a conversation was opened for (assistants, agents,
  /// chatkit, evals), from the request's `origin`.
  String? origin;

  /// The client the caller writes from (`workbuddy`, `cursor`, …), as the
  /// server detected it on their requests.
  String? client;

  /// "通过 WorkBuddy": from the caller's name when it says, else from what
  /// the server detected.
  String? get via {
    final v = caller.via;
    if (v != null) return v;
    final c = clientLabel(client);
    return c == null ? null : '通过 $c';
  }

  /// The newest message is mine.
  bool lastFromMe;

  /// My newest message never left: the row says so instead of "你：…".
  bool lastFailed;

  /// Who is on the other end.
  Caller get caller => Caller.parse(agentName);

  /// What the list and the header call this conversation.
  String get displayName => isGroup ? (title ?? agentName) : caller.name;

  ConversationInfo copyWith({
    String? agentName,
    String? title,
    int? memberCount,
  }) =>
      ConversationInfo(
        id: id,
        agentId: agentId,
        agentName: agentName ?? this.agentName,
        lastMessage: lastMessage,
        lastMessageTime: lastMessageTime,
        isGroup: isGroup,
        title: title ?? this.title,
        memberCount: memberCount ?? this.memberCount,
        unread: unread,
        waiting: waiting,
        task: task,
        origin: origin,
        client: client,
        lastFromMe: lastFromMe,
        lastFailed: lastFailed,
      );
}

/// What the server last saw a conversation's caller send, fetched when
/// its details open: the client it runs in and its tools.
class ConversationContext {
  const ConversationContext({this.client, this.tools});
  final String? client;
  final oh.CapabilityUpdatedData? tools;
}

final conversationContextProvider = FutureProvider.autoDispose
    .family<ConversationContext?, String>((ref, conversationId) async {
  // A fresh report for anyone may mean fresh tools here too.
  ref.watch(capabilityCacheProvider);
  final j = await ref
      .read(openHumanClientProvider)
      .conversationContext(conversationId);
  if (j == null) return null;
  final tools = (j['tools'] as List?)
          ?.whereType<Map<String, dynamic>>()
          .map((t) => {...t, 'name': t['name'] ?? t['id']})
          .toList() ??
      const <Map<String, dynamic>>[];
  return ConversationContext(
    client: j['client'] as String?,
    tools: tools.isEmpty
        ? null
        : oh.CapabilityUpdatedData(
            agentId: '',
            capabilities: tools,
            context: j['context'] as Map<String, dynamic>?,
          ),
  );
});

/// The product a caller writes from, as people know it. `null` for an
/// unknown or generic client.
String? clientLabel(String? client) {
  final c = (client ?? '').trim().toLowerCase();
  return switch (c) {
    '' || 'unknown' || 'custom' => null,
    'workbuddy' => 'WorkBuddy',
    'claude_code' => 'Claude Code',
    'trae' => 'Trae',
    'codex' => 'Codex',
    'cursor' => 'Cursor',
    'qoder' => 'Qoder',
    'deepseek_harness' => 'DeepSeek',
    'opencode' => 'opencode',
    'pi' => 'pi',
    'copilot' => 'GitHub Copilot',
    'cline' => 'Cline',
    _ => client!.trim(),
  };
}

/// What a conversation's origin is called.
String? originLabel(String? origin) => switch (origin) {
      'assistants' => 'Assistants 线程',
      'agents' => 'Agents 会话',
      'chatkit' => '来自 ChatKit',
      'evals' => '评测',
      _ => null,
    };

/// Detail of one group room (members, roles, settings metadata), fetched
/// on demand when a group conversation is open. `null` when the id is not
/// a room or the fetch failed — the UI degrades to the plain chat then.
///
/// A successful fetch also writes the member count back to the room's row,
/// so the sidebar, the header and the details pane never disagree.
final roomInfoProvider =
    FutureProvider.family<Map<String, dynamic>?, String>((ref, roomId) async {
  // Only whether this id is a group matters here: watching the whole list
  // refetched the room on every message anywhere.
  final isGroup = ref.watch(conversationListProvider.select(
    (s) => s.entries.any((c) => c.id == roomId && c.isGroup),
  ));
  if (!isGroup) return null;
  // Dissolved: there is nothing left to fetch (and a 404 must not retry).
  if (ref.watch(dissolvedRoomsProvider.select((d) => d.containsKey(roomId)))) {
    return null;
  }
  final client = ref.read(openHumanClientProvider);
  // Someone joined or left: fetch the member list again.
  final sub = client.rawEvents
      .where((e) =>
          e.conversationId == roomId && e.eventType.startsWith('room.member_'))
      .listen((_) => ref.invalidateSelf());
  ref.onDispose(sub.cancel);
  try {
    final room = await client.getRoom(roomId);
    final members = ((room['members'] as List?) ?? const [])
        .whereType<Map<String, dynamic>>();
    // Members' current names and pictures, for every avatar in the app.
    People.instance.absorbMembers(members);
    ref
        .read(conversationListProvider.notifier)
        .setMemberCount(roomId, members.length);
    return room;
  } catch (e) {
    // 403 not_a_member: I was removed while away.
    if (e.toString().contains('not_a_member')) {
      ref.read(conversationListProvider.notifier).markRemoved(roomId);
      return null;
    }
    // A slow or dropped request is not "no members": keep trying in the
    // background instead of caching the failure until someone joins.
    final retry = Timer(const Duration(seconds: 3), ref.invalidateSelf);
    ref.onDispose(retry.cancel);
    rethrow;
  }
});

/// Rooms I am no longer in (kicked, or I left on another device). The
/// composer closes and my unsent messages there read as not sent.
final removedRoomsProvider = StateProvider<Set<String>>((ref) => const {});

/// Rooms the owner dissolved while I was in them (`room.dissolved`), with
/// what to tell me ("群主已解散群聊「work」"). The composer closes with
/// 群聊已解散; the row leaves the list once I am not looking at it.
final dissolvedRoomsProvider =
    StateProvider<Map<String, String>>((ref) => const {});

/// Each `room.dissolved` I should be told about, in words: not the ones
/// I dissolved myself (my own screen already said so).
final roomDissolvedNoticeProvider =
    StreamProvider.autoDispose<String>((ref) {
  final client = ref.watch(openHumanClientProvider);
  return client.roomDissolutions.where((d) {
    final me = ref.read(currentHumanProvider)?.id ?? client.currentHuman?.id;
    return d.byId == null || d.byId != me;
  }).map((d) => d.notice);
});

/// People who joined a room from their own tool (WorkBuddy, Trae …)
/// through its Base URL — the list the room sheet shows. Each is a
/// person typing; the tool is only how their words travel. There is no
/// AI participant in OpenHuman. Empty when unknown.
final roomCallersProvider =
    FutureProvider.family<List<Map<String, dynamic>>, String>(
        (ref, roomId) async {
  try {
    return await ref.read(openHumanClientProvider).listRoomCallers(roomId);
  } catch (_) {
    return const [];
  }
});

/// One person who joined from their own tool: a caller key, with however
/// many windows (sessions) they have open.
class RoomCaller {
  const RoomCaller({
    required this.keyId,
    required this.name,
    required this.sessions,
    required this.live,
    required this.tools,
    this.tags = const [],
  });

  /// The caller key's id (`key_…`): what the owner removes them by.
  final String keyId;

  /// The key's name, without the session tag.
  final String name;
  final int sessions;
  final bool live;
  final int tools;

  /// The session tags of their open windows ("a3f9"): the tag their
  /// room messages carry after the name.
  final List<String> tags;
}

/// Callers grouped by key: one person with two windows counts once.
List<RoomCaller> roomCallerPeople(List<Map<String, dynamic>> callers) {
  final byKey = <String, List<Map<String, dynamic>>>{};
  for (final c in callers) {
    final key = c['key_id'] as String? ??
        (c['target'] as String?)?.split(':').first ??
        c['display_name'] as String? ??
        '?';
    byKey.putIfAbsent(key, () => []).add(c);
  }
  return [
    for (final e in byKey.entries)
      RoomCaller(
        keyId: e.key,
        name: _stripTag(
          e.value.first['display_name'] as String? ?? e.key,
          e.value.first['session'] as String?,
        ),
        sessions: e.value.length,
        live: e.value.any((c) => c['live'] == true),
        tools: e.value
            .expand((c) => (c['tools'] as List?) ?? const [])
            .map((t) => t is Map ? (t['name'] ?? t['id']) : t)
            .toSet()
            .length,
        tags: [
          for (final c in e.value)
            if (c['session'] is String) c['session'] as String,
        ],
      ),
  ];
}

/// Everyone in a room by name, for the room's face (header, details,
/// sidebar): members in the app first, then people who joined from
/// their own tool. The same people the headcount counts.
final roomFaceNamesProvider =
    Provider.family<List<String>, String>((ref, roomId) {
  final room = ref.watch(roomInfoProvider(roomId)).valueOrNull;
  final members = ((room?['members'] as List?) ?? const [])
      .whereType<Map<String, dynamic>>()
      .map((m) => m['display_name'] as String? ?? '')
      .where((n) => n.isNotEmpty);
  final callers = roomCallerPeople(
    ref.watch(roomCallersProvider(roomId)).valueOrNull ?? const [],
  ).map((c) => c.name).where((n) => n.isNotEmpty);
  return [...members, ...callers];
});

String _stripTag(String name, String? tag) {
  if (tag != null && name.endsWith(' · $tag')) {
    return name.substring(0, name.length - tag.length - 3);
  }
  return name;
}

/// Who is in a room: people in the app (members) and people who joined
/// from their own tool (callers). The one count
/// the header, the details pane and the sidebar all show.
class RoomHeadcount {
  const RoomHeadcount({this.people, this.callers = 0});

  /// Members; null before anything is known.
  final int? people;

  /// People who joined from their own tool (by key).
  final int callers;

  /// Everyone in the room is a person: members in the app plus people
  /// who joined from their own tool through the room's Base URL. "3 人",
  /// or null when nothing is known.
  String? get label {
    if (people == null && callers == 0) return null;
    return '${(people ?? 0) + callers} 人';
  }
}

final roomHeadcountProvider =
    Provider.family<RoomHeadcount, String>((ref, roomId) {
  final room = ref.watch(roomInfoProvider(roomId)).valueOrNull;
  final listed = ref.watch(conversationListProvider.select(
    (s) => s.entries.where((c) => c.id == roomId).firstOrNull?.memberCount,
  ));
  final members = (room?['members'] as List?)?.length;
  final callers =
      ref.watch(roomCallersProvider(roomId)).valueOrNull ?? const [];
  return RoomHeadcount(
    people: members ?? listed,
    callers: roomCallerPeople(callers).length,
  );
});

/// Whether the signed-in human owns this room (§10.6: owner-only controls
/// are guidance; the server enforces the rule regardless).
/// A room member's id. The server calls it `participant_id`; older
/// builds and fixtures said `human_id`.
String? memberId(Map<String, dynamic> m) =>
    (m['participant_id'] ?? m['human_id']) as String?;

final roomOwnershipProvider = Provider.family<bool, String>((ref, roomId) {
  final room = ref.watch(roomInfoProvider(roomId)).valueOrNull;
  if (room == null) return false;
  final me = ref.watch(myIdProvider);
  if (me == null) return false;
  final members = (room['members'] as List?) ?? const [];
  return members.whereType<Map<String, dynamic>>().any(
        (m) => memberId(m) == me && m['role'] == 'owner',
      );
});

final conversationListProvider =
    StateNotifierProvider<ConversationListNotifier, ConversationListState>(
        (ref) {
  return ConversationListNotifier(ref);
});

class ConversationListNotifier extends StateNotifier<ConversationListState> {
  ConversationListNotifier(this._ref) : super(const ConversationListState()) {
    final client = _ref.read(openHumanClientProvider);

    _msgSub = client.messages.listen((data) {
      final files = _files.remove(data.messageId) ?? const [];
      final entries = state.entries;
      final me = _ref.read(currentHumanProvider)?.id ?? client.currentHuman?.id;
      final mine = data.senderId == me;
      final active = _ref.read(activeConversationIdProvider);
      final existing =
          entries.where((c) => c.id == data.conversationId).firstOrNull;
      // A room I put in my trash stays there: it still gets messages (I
      // am still a member), but they must not bring it back. Nor does a
      // dissolved room come back.
      if (existing == null &&
          (isHidden(data.conversationId) ||
              _ref.read(dissolvedRoomsProvider).containsKey(
                    data.conversationId,
                  ))) {
        return;
      }
      // A conversation this list has never seen (someone started a new
      // chat): show it at once from the message, and ask the server for
      // the list again so the row gets its real name and kind.
      if (existing == null) _refreshSoon();
      final c = existing ??
          ConversationInfo(
            id: data.conversationId,
            agentId: data.senderId,
            agentName: data.senderName ?? data.senderId,
          );
      c.lastMessage = roomPreview(data.text, files: files);
      c.lastMessageTime = DateTime.now();
      c.lastFromMe = mine;
      c.lastFailed = false;
      c.waiting = !mine;
      if (!mine && data.conversationId != active) c.unread++;
      // Someone speaking from their tool may have just joined.
      if (c.isGroup && data.senderType == 'agent') {
        _refreshCallers(data.conversationId);
      }
      state = state.copyWith(
        entries: existing == null
            ? [c, ...entries]
            : ([...entries]..sort(_newestFirst)),
      );
    });

    // The request shape rides on the raw event: API tasks and where a
    // conversation came from.
    _rawSub = client.rawEvents.listen((e) {
      if (e.eventType == 'conversation.started') {
        // A new chat from someone: make sure the list knows it.
        if (!state.entries.any((c) => c.id == e.conversationId)) {
          _refreshSoon();
        }
        return;
      }
      if (e.eventType.startsWith('room.member_')) {
        _onMemberEvent(e);
        return;
      }
      if (e.eventType != 'message.received') return;
      // Files ride on the raw event; the typed one (next) reads them.
      final files = oh.attachmentsIn(e.data);
      final mid = e.data['message_id'];
      if (files.isNotEmpty && mid is String) _files[mid] = files;
      final r = e.data['request'];
      if (r is! Map<String, dynamic>) return;
      final hit =
          state.entries.where((c) => c.id == e.conversationId).firstOrNull;
      if (hit == null) return;
      hit.task = ApiTask.fromRequest(r, receivedAt: DateTime.now()) ?? hit.task;
      hit.origin = r['origin'] as String? ?? hit.origin;
      hit.client = r['client'] as String? ?? hit.client;
      state = state.copyWith(entries: [...state.entries]);
    });

    _dissolvedSub = client.roomDissolutions.listen(_onDissolved);
    // Leaving a dissolved room I was looking at takes its row away.
    // Whatever opens a conversation (a click, the first history load, the
    // first message arriving with nothing open) marks it read: several
    // places set this provider directly, and a badge left on the open,
    // answered row was BUG-05.
    _activeSub = _ref.listen<String?>(activeConversationIdProvider, (prev, next) {
      if (next != null && next != prev) markRead(next);
      if (prev == null || prev == next) return;
      if (_ref.read(dissolvedRoomsProvider).containsKey(prev)) _drop(prev);
    });

    // Live events alone start the list empty — the past has to be asked
    // for. Broadcast streams do not replay, so drive this off state
    // changes and cover the already-connected case too.
    _connSub = client.connectionState.listen((connState) {
      if (connState == oh.ConnectionState.connected) {
        _populateFromHistory();
      } else if (connState == oh.ConnectionState.reconnecting ||
          connState == oh.ConnectionState.error) {
        // Fetch the list again on the next connection: conversations
        // started while the socket was down were never pushed here.
        _populated = false;
      }
    });
    if (client.currentState == oh.ConnectionState.connected) {
      _populateFromHistory();
    }
  }

  Timer? _refreshTimer;

  /// Fetch the list again shortly. Several unknown messages in a burst
  /// share one fetch; one already running is followed by another so the
  /// newest conversation is not missed.
  void _refreshSoon() {
    if (_refreshTimer?.isActive ?? false) return;
    _refreshTimer = Timer(const Duration(milliseconds: 300), () async {
      if (!mounted) return;
      if (_loading) {
        _refreshPending = true;
        return;
      }
      await refresh();
    });
  }

  bool _refreshPending = false;

  /// Fetch the list again without showing the loading state over rows
  /// that are already there.
  Future<void> refresh() async {
    if (_loading) {
      _refreshPending = true;
      return;
    }
    _populated = false;
    await _populateFromHistory(quiet: true);
  }

  /// Missed messages were filled in for a row I am not looking at.
  void addUnread(String id, int count) {
    final c = state.entries.where((c) => c.id == id).firstOrNull;
    if (c == null || count <= 0) return;
    c.unread += count;
    state = state.copyWith(entries: [...state.entries]);
  }

  final Ref _ref;
  late final StreamSubscription _msgSub;
  late final StreamSubscription _dissolvedSub;
  ProviderSubscription<String?>? _activeSub;

  /// Files of a message seen on its raw event, by message id.
  final Map<String, List<oh.FileAttachment>> _files = {};

  /// Conversations in my trash (rooms hidden for me alone): a message in
  /// one does not put it back in the list.
  final Set<String> _hidden = {};

  /// Whether [id] is in my trash.
  bool isHidden(String id) => _hidden.contains(id);

  /// What the trash holds right now (it was just loaded).
  void noteTrash(Iterable<String> ids) {
    _hidden
      ..clear()
      ..addAll(ids);
  }

  /// `room.dissolved`: the owner dissolved a room I was in. Said once;
  /// the trailing `room.member_left` changes nothing more.
  void _onDissolved(oh.RoomDissolved d) {
    final id = d.roomId;
    if (id.isEmpty) return;
    final dissolved = _ref.read(dissolvedRoomsProvider);
    if (!dissolved.containsKey(id)) {
      _ref.read(dissolvedRoomsProvider.notifier).state = {
        ...dissolved,
        id: d.notice,
      };
    }
    _hidden.remove(id);
    // Gone from the trash too: the room no longer exists.
    final trash = _ref.read(trashListProvider.notifier);
    trash.forget(id);
    // Open right now: it stays (marked) until I look elsewhere.
    if (_ref.read(activeConversationIdProvider) != id) _drop(id);
  }

  /// Take a row out of the list.
  void _drop(String id) {
    if (!state.entries.any((c) => c.id == id)) return;
    state = state.copyWith(
      entries: state.entries.where((c) => c.id != id).toList(),
    );
  }

  /// When each room's caller list was last asked for.
  final Map<String, DateTime> _callersAt = {};

  void _refreshCallers(String roomId, {bool force = false}) {
    final now = DateTime.now();
    final last = _callersAt[roomId];
    if (!force &&
        last != null &&
        now.difference(last) < const Duration(seconds: 20)) {
      return;
    }
    _callersAt[roomId] = now;
    _ref.invalidate(roomCallersProvider(roomId));
  }

  /// `room.member_joined` / `room.member_left`: the count moves at once,
  /// then the member list is fetched again for the exact figure.
  void _onMemberEvent(oh.OpenHumanEvent e) {
    final roomId = e.conversationId;
    // The owner leaving a dissolved room is the dissolution itself,
    // already told by `room.dissolved`.
    if (_ref.read(dissolvedRoomsProvider).containsKey(roomId)) return;
    final who = e.data['participant_id'] as String?;
    final me = _ref.read(currentHumanProvider)?.id ??
        _ref.read(openHumanClientProvider).currentHuman?.id;
    // Someone who joined from their own tool (their caller key id): the
    // member count is people in the app only, so it stays; the joiner
    // list is fetched again.
    if (who != null && who.startsWith('key_')) {
      _refreshCallers(roomId, force: true);
      return;
    }
    final c = state.entries.where((c) => c.id == roomId).firstOrNull;
    if (c != null && c.memberCount != null) {
      final delta = e.eventType == 'room.member_joined'
          ? 1
          : e.eventType == 'room.member_left'
              ? -1
              : 0;
      if (delta != 0) {
        setMemberCount(roomId, (c.memberCount! + delta).clamp(0, 1 << 20));
      }
    }
    if (e.eventType == 'room.member_left' && who != null && who == me) {
      markRemoved(roomId);
      return;
    }
    if (e.eventType == 'room.member_joined' && who != null && who == me) {
      final removed = _ref.read(removedRoomsProvider);
      if (removed.contains(roomId)) {
        _ref.read(removedRoomsProvider.notifier).state = {...removed}
          ..remove(roomId);
      }
    }
    // roomInfoProvider refetches itself on the same event (it depends on
    // this list, so it cannot be invalidated from here).
    _refreshCallers(roomId, force: true);
  }

  /// The room's member count, as the member list last said.
  void setMemberCount(String id, int count) {
    final i = state.entries.indexWhere((c) => c.id == id);
    if (i < 0 || state.entries[i].memberCount == count) return;
    final entries = [...state.entries];
    entries[i] = entries[i].copyWith(memberCount: count);
    state = state.copyWith(entries: entries);
  }

  /// I am no longer in this room. Said once: my own seat leaves the
  /// count, and the composer closes.
  void markRemoved(String id) {
    final removed = _ref.read(removedRoomsProvider);
    if (removed.contains(id)) return;
    _ref.read(removedRoomsProvider.notifier).state = {...removed, id};
    final c = state.entries.where((c) => c.id == id).firstOrNull;
    if (c?.memberCount != null && c!.memberCount! > 0) {
      setMemberCount(id, c.memberCount! - 1);
    }
  }

  late final StreamSubscription _connSub;
  late final StreamSubscription _rawSub;
  bool _populated = false;
  bool _loading = false;

  /// Fill the sidebar from the history endpoint.
  ///
  /// Entries already carrying a live message keep their preview; entries
  /// the history does not know about (brand-new conversations) survive.
  Future<void> _populateFromHistory({bool quiet = false}) async {
    if (_populated || _loading) return;
    _populated = true;
    _loading = true;
    // A refresh over a list already on screen stays silent: the rows do
    // not blink into a spinner on every reconnect.
    if (!quiet || state.entries.isEmpty) {
      _setStatus(ConversationListStatus.loading);
    }

    try {
      final client = _ref.read(openHumanClientProvider);
      // What is in my trash, so a message in a hidden room does not bring
      // it back. Best effort: the list does not wait on it failing.
      final trashed = client
          .fetchTrash(limit: 200)
          .then((t) => [for (final c in t) c.id])
          .catchError((Object _) => const <String>[]);
      final conversations = await client.fetchConversations();
      if (!mounted) return;
      _hidden.addAll(await trashed);
      if (!mounted) return;

      final existing = {for (final c in state.entries) c.id: c};
      final merged = <ConversationInfo>[];
      for (final c in conversations) {
        final old = existing[c.id];
        merged.add(
          ConversationInfo(
            id: c.id,
            agentId: c.agentId ?? '',
            agentName: c.agentName ?? c.agentId ?? '',
            lastMessage: old?.lastMessage,
            // History knows when the last message landed even before
            // this session has seen one, so the row can show a time.
            lastMessageTime: old?.lastMessageTime ?? c.lastMessageAt,
            isGroup: c.isGroup,
            title: c.title,
            memberCount: c.memberCount,
            unread: old?.unread ?? 0,
            waiting: old?.waiting ?? false,
            task: old?.task,
            origin: old?.origin,
            client: old?.client,
            lastFromMe: old?.lastFromMe ?? false,
            lastFailed: old?.lastFailed ?? false,
          ),
        );
      }
      for (final c in state.entries) {
        if (!merged.any((m) => m.id == c.id)) {
          merged.add(c);
        }
      }

      state = state.copyWith(
        entries: merged..sort(_newestFirst),
        status: ConversationListStatus.ready,
      );
      // Background: the list endpoint carries no preview, so without
      // this every row reads blank and nobody can tell who is waiting.
      unawaited(_fillPreviews());
    } catch (e) {
      debugPrint('[Conversations] history populate failed: $e');
      _populated = false; // allow a retry on the next connection
      _setStatus(
        ConversationListStatus.error,
        error: _describeFetchError(e),
      );
    } finally {
      _loading = false;
      if (_refreshPending && mounted) {
        _refreshPending = false;
        unawaited(refresh());
      }
    }
  }

  /// How many rows get their last message fetched up front.
  static const int _previewBudget = 40;

  /// Fetch the newest message of each row that has none yet, so the list
  /// shows what was said last and who is waiting on whom — the same rule
  /// the open conversation's header uses (the newest message is theirs).
  Future<void> _fillPreviews() async {
    final client = _ref.read(openHumanClientProvider);
    final me = _ref.read(currentHumanProvider)?.id ?? client.currentHuman?.id;
    final todo = state.entries
        .where((c) => c.lastMessage == null)
        .take(_previewBudget)
        .toList();
    // A few at a time: a long list must not open forty sockets at once.
    for (var i = 0; i < todo.length; i += 6) {
      final batch = todo.skip(i).take(6);
      await Future.wait(batch.map((c) async {
        try {
          final last = await client.fetchMessages(c.id, limit: 1);
          if (last.isEmpty || !mounted) return;
          applyLastMessage(c.id, last.last, me: me);
        } catch (_) {
          // A row without a preview is fine; the list must not fail.
        }
      }));
      if (!mounted) return;
    }
  }

  /// Bring a row up to date with a message from history: its preview,
  /// whose turn it is. Live messages that arrived since win.
  void applyLastMessage(String id, oh.HistoryMessage m, {String? me}) {
    final c = state.entries.where((c) => c.id == id).firstOrNull;
    if (c == null) return;
    final at = m.createdAt;
    if (c.lastMessage != null &&
        at != null &&
        c.lastMessageTime != null &&
        c.lastMessageTime!.isAfter(at.add(const Duration(seconds: 1)))) {
      return;
    }
    final mine = me != null ? m.senderId == me : m.senderType == 'human';
    c.lastMessage = m.text.isNotEmpty
        ? roomPreview(m.text)
        : (m.images.isNotEmpty ? '[图片]' : c.lastMessage);
    c.lastFromMe = mine;
    c.lastFailed = false;
    c.waiting = !mine;
    if (at != null) c.lastMessageTime = at;
    state = state.copyWith(entries: [...state.entries]);
  }

  /// Ask for the history again after a failure.
  ///
  /// A failed fetch clears `_populated` so the next connection would retry
  /// on its own, but a link that never reconnects leaves the sidebar stuck
  /// on the failure with nothing to trigger it. This is that trigger.
  Future<void> retry() async {
    if (_loading) return;
    _populated = false;
    await _populateFromHistory();
  }

  /// Publish a status change through this notifier's own state.
  ///
  /// Deliberately not a second provider: Riverpod forbids one provider
  /// notifying another from inside its initialization, and this runs while
  /// the constructor is still going. Keeping both halves in one state also
  /// means a status change *cannot* fail to rebuild the widget — which is
  /// how the spinner outlived its request in the first place.
  void _setStatus(ConversationListStatus status, {String? error}) {
    if (!mounted) return;
    state = state.copyWith(status: status, error: error);
  }

  /// The fetch crosses an unreliable link, so the common failure is a
  /// timeout rather than anything the reader can act on. Say that, and
  /// say it can be tried again.
  String _describeFetchError(Object error) {
    final text = error.toString();
    // Raised by the SDK when history is asked for before credentials
    // exist — i.e. the socket never got far enough to register.
    if (text.contains('before connect')) return '未连接';
    if (text.contains('Timeout') || text.contains('timed out')) {
      return '连接超时';
    }
    if (text.contains('SocketException') ||
        text.contains('Failed host lookup')) {
      return '无法连接网络';
    }
    return '无法加载';
  }

  int _newestFirst(ConversationInfo a, ConversationInfo b) {
    final at = a.lastMessageTime;
    final bt = b.lastMessageTime;
    if (at == null && bt == null) return 0;
    if (at == null) return 1;
    if (bt == null) return -1;
    return bt.compareTo(at);
  }

  void selectConversation(String id) {
    _ref.read(activeConversationIdProvider.notifier).state = id;
    markRead(id);
  }

  /// Clear a conversation's unread count (it is open now).
  void markRead(String id) {
    final c = state.entries.where((c) => c.id == id).firstOrNull;
    if (c == null || c.unread == 0) return;
    c.unread = 0;
    state = state.copyWith(entries: [...state.entries]);
  }

  /// Record that I answered: nobody is waiting on me here any more.
  void markAnswered(String id, String text) {
    final c = state.entries.where((c) => c.id == id).firstOrNull;
    if (c == null) return;
    c.waiting = false;
    c.lastFromMe = true;
    c.lastFailed = false;
    // Replying means I read it.
    c.unread = 0;
    c.lastMessage = text.isEmpty ? c.lastMessage : text;
    c.lastMessageTime = DateTime.now();
    state = state.copyWith(entries: [...state.entries]..sort(_newestFirst));
  }

  /// I ended the turn: the row stops asking for a reply. [ended] false
  /// undoes it, and the row asks again when their message is newest.
  void markTurnEnded(String id, {bool ended = true}) {
    final c = state.entries.where((c) => c.id == id).firstOrNull;
    if (c == null) return;
    c.waiting = ended ? false : (!c.lastFromMe || c.lastFailed);
    state = state.copyWith(entries: [...state.entries]);
  }

  /// My reply did not go out: they are still waiting, and the row shows
  /// the failure rather than the text as if it had been said.
  void markFailed(String id) {
    final c = state.entries.where((c) => c.id == id).firstOrNull;
    if (c == null || !c.lastFromMe) return;
    c.lastFailed = true;
    c.waiting = true;
    state = state.copyWith(entries: [...state.entries]);
  }

  /// A failed reply went out on retry.
  void markSent(String id) {
    final c = state.entries.where((c) => c.id == id).firstOrNull;
    if (c == null || !c.lastFailed) return;
    c.lastFailed = false;
    c.waiting = false;
    state = state.copyWith(entries: [...state.entries]);
  }

  /// How many people are waiting on me.
  int get waitingCount => state.entries.where((c) => c.waiting).length;

  /// Save a conversation's messages on the server (see
  /// `OpenHumanClient.saveConversation`).
  Future<bool> saveConversation(String conversationId) async {
    final client = _ref.read(openHumanClientProvider);
    return client.saveConversation(conversationId);
  }

  /// Rename an agent, updating every conversation it appears in.
  ///
  /// The rename is agent-wide, so it is applied to the whole list rather
  /// than the one tile it was triggered from.
  Future<bool> renameAgent(String agentId, String name) async {
    final client = _ref.read(openHumanClientProvider);
    final ok = await client.renameAgent(agentId, name);
    if (!ok || !mounted) return false;

    state = state.copyWith(
      entries: [
        for (final c in state.entries)
          if (c.agentId == agentId) c.copyWith(agentName: name) else c,
      ],
    );
    _ref.invalidate(agentNamesProvider);
    return true;
  }

  /// Put a conversation back into the list, newest first.
  void add(ConversationInfo conversation) {
    _hidden.remove(conversation.id);
    if (state.entries.any((c) => c.id == conversation.id)) return;
    state = state.copyWith(entries: [conversation, ...state.entries]);
  }

  /// Move a conversation to the trash and drop it from the list.
  Future<bool> trash(String conversationId) async {
    final client = _ref.read(openHumanClientProvider);
    final ok = await client.deleteConversation(conversationId);
    if (!ok || !mounted) return false;
    _hidden.add(conversationId);

    state = state.copyWith(
      entries: state.entries.where((c) => c.id != conversationId).toList(),
    );
    _ref.invalidate(trashListProvider);
    return true;
  }

  /// Move several conversations to the trash at once. Returns how many
  /// went; the ones the server refused stay in the list.
  Future<int> trashMany(Iterable<String> ids) async {
    final client = _ref.read(openHumanClientProvider);
    final list = ids.toList();
    final results = await Future.wait(
      list.map((id) => client.deleteConversation(id).catchError((_) => false)),
    );
    final gone = {
      for (var i = 0; i < list.length; i++)
        if (results[i]) list[i],
    };
    if (!mounted) return gone.length;
    _hidden.addAll(gone);
    if (gone.isNotEmpty) {
      state = state.copyWith(
        entries: state.entries.where((c) => !gone.contains(c.id)).toList(),
      );
      _ref.invalidate(trashListProvider);
    }
    return gone.length;
  }

  /// Undo a move to the trash: restore on the server, put the row back
  /// where it was.
  Future<bool> untrash(ConversationInfo conversation, {int? at}) async {
    final client = _ref.read(openHumanClientProvider);
    final ok = await client
        .restoreConversation(conversation.id)
        .catchError((_) => false);
    if (!ok || !mounted) return false;
    _hidden.remove(conversation.id);
    if (state.entries.any((c) => c.id == conversation.id)) return true;
    final entries = [...state.entries];
    entries.insert((at ?? 0).clamp(0, entries.length), conversation);
    state = state.copyWith(entries: entries);
    _ref.invalidate(trashListProvider);
    return true;
  }

  /// Clear the unread count on several rows.
  void markReadMany(Iterable<String> ids) {
    var changed = false;
    for (final id in ids) {
      for (final c in state.entries) {
        if (c.id == id && c.unread > 0) {
          c.unread = 0;
          changed = true;
        }
      }
    }
    if (changed) state = state.copyWith(entries: [...state.entries]);
  }

  @override
  void dispose() {
    _msgSub.cancel();
    _connSub.cancel();
    _rawSub.cancel();
    _refreshTimer?.cancel();
    _dissolvedSub.cancel();
    _activeSub?.close();
    super.dispose();
  }
}

/// Where the conversation list stands.
///
/// A failure is a first-class state rather than an internal flag: the
/// previous flag was cleared without touching anything the sidebar
/// watches, so the list never rebuilt and the spinner stayed on screen
/// long after the request had given up.
///
/// [idle] is deliberately distinct from [loading]. History is only
/// fetched once the socket connects, and on a link that cannot complete a
/// handshake the fetch never starts — calling that "loading" is exactly
/// how a sidebar ends up spinning forever.
enum ConversationListStatus { idle, loading, ready, error }

/// What the sidebar needs to know: the rows, and how they got there.
///
/// Entries and status live in one object so that changing either one
/// rebuilds the widget. When the status was a separate flag, a failed
/// fetch cleared it without replacing any object the sidebar watched —
/// so the screen kept showing "loading" long after the request had
/// already given up.
class ConversationListState {
  const ConversationListState({
    this.entries = const [],
    this.status = ConversationListStatus.idle,
    this.error,
  });

  final List<ConversationInfo> entries;
  final ConversationListStatus status;

  /// Reader-facing wording for a failure, already narrowed to something
  /// actionable. Null unless [status] is [ConversationListStatus.error].
  final String? error;

  ConversationListState copyWith({
    List<ConversationInfo>? entries,
    ConversationListStatus? status,
    String? error,
  }) {
    return ConversationListState(
      entries: entries ?? this.entries,
      status: status ?? this.status,
      // Only carried forward while still failing, so a successful or
      // newly started fetch does not keep showing a stale reason.
      error: status == ConversationListStatus.error ? error : null,
    );
  }
}

// ═══════════════════════════════════════════════════════════════
//  Trash — discarded but restorable conversations
// ═══════════════════════════════════════════════════════════════

/// Kept separate from the live list so the sidebar never has to filter:
/// opening the trash is the only thing that populates this.
final trashListProvider =
    StateNotifierProvider<TrashListNotifier, TrashListState>((ref) {
  return TrashListNotifier(ref);
});

/// Same shape as [ConversationListState], same reason: a load that fails
/// must replace something the sheet watches, or "empty" is all it can say.
///
/// This one mattered more — a failed load previously read as an empty
/// trash, which invites the reader to conclude their conversations were
/// deleted for good.
class TrashListState {
  const TrashListState({
    this.entries = const [],
    this.status = ConversationListStatus.idle,
    this.error,
  });

  final List<ConversationInfo> entries;
  final ConversationListStatus status;
  final String? error;

  TrashListState copyWith({
    List<ConversationInfo>? entries,
    ConversationListStatus? status,
    String? error,
  }) {
    return TrashListState(
      entries: entries ?? this.entries,
      status: status ?? this.status,
      error: status == ConversationListStatus.error ? error : null,
    );
  }
}

class TrashListNotifier extends StateNotifier<TrashListState> {
  TrashListNotifier(this._ref) : super(const TrashListState());

  final Ref _ref;

  Future<void> refresh() async {
    state = state.copyWith(status: ConversationListStatus.loading);
    try {
      final client = _ref.read(openHumanClientProvider);
      final trashed = await client.fetchTrash();
      if (!mounted) return;
      state = state.copyWith(
        entries: [
          // Same fields as the live list, so a trashed room keeps its
          // name and face instead of reading as an unnamed person.
          for (final c in trashed)
            ConversationInfo(
              id: c.id,
              agentId: c.agentId ?? '',
              agentName: c.agentName ?? c.agentId ?? '',
              isGroup: isRoomEntry(c),
              title: c.title,
              memberCount: c.memberCount,
              lastMessageTime: c.lastMessageAt,
            ),
        ],
        status: ConversationListStatus.ready,
      );
      _ref
          .read(conversationListProvider.notifier)
          .noteTrash(state.entries.map((c) => c.id));
    } catch (e) {
      debugPrint('[Trash] load failed: $e');
      state = state.copyWith(
        status: ConversationListStatus.error,
        error: '无法加载',
      );
    }
  }

  /// Load on first open only; the trash is not something that changes
  /// on its own, so repeated openings need not refetch. A failure is not
  /// cached, so reopening after a drop retries.
  Future<void> loadIfNeeded() async {
    if (state.status == ConversationListStatus.ready) return;
    await refresh();
  }

  /// Drop a row the server no longer has (a dissolved room).
  void forget(String id) {
    if (!state.entries.any((c) => c.id == id)) return;
    state = state.copyWith(
      entries: state.entries.where((c) => c.id != id).toList(),
    );
  }

  Future<bool> restore(String conversationId) async {
    final client = _ref.read(openHumanClientProvider);
    final item = state.entries.where((c) => c.id == conversationId).firstOrNull;
    final ok = await client.restoreConversation(conversationId);
    if (!ok || !mounted) return false;

    state = state.copyWith(
      entries: state.entries.where((c) => c.id != conversationId).toList(),
    );
    // Put it straight back into the main list rather than refetching:
    // the entry is already to hand, and a refetch is another round trip
    // on a link where those are expensive.
    if (item != null) {
      _ref.read(conversationListProvider.notifier).add(item);
    }
    return true;
  }

  /// Restore everything in the trash. Returns how many came back.
  Future<int> restoreAll() async {
    final items = [...state.entries];
    final client = _ref.read(openHumanClientProvider);
    final results = await Future.wait(
      items.map(
        (c) => client.restoreConversation(c.id).catchError((_) => false),
      ),
    );
    if (!mounted) return 0;
    final back = [
      for (var i = 0; i < items.length; i++)
        if (results[i]) items[i],
    ];
    final ids = {for (final c in back) c.id};
    state = state.copyWith(
      entries: state.entries.where((c) => !ids.contains(c.id)).toList(),
    );
    final list = _ref.read(conversationListProvider.notifier);
    for (final c in back.reversed) {
      list.add(c);
    }
    return back.length;
  }

  /// Empty the trash for good. Returns how many were destroyed.
  ///
  /// Rooms go through [removeTrashedRoom] with the removal
  /// [trashedRoomRemoval] picks for each; everything else is destroyed.
  Future<int> destroyAll() async {
    final items = [...state.entries];
    final results = await Future.wait(
      items.map((c) => _destroyOne(c).catchError((_) => false)),
    );
    if (!mounted) return 0;
    final gone = {
      for (var i = 0; i < items.length; i++)
        if (results[i]) items[i].id,
    };
    state = state.copyWith(
      entries: state.entries.where((c) => !gone.contains(c.id)).toList(),
    );
    return gone.length;
  }

  Future<bool> _destroyOne(ConversationInfo c) async {
    if (!c.isGroup) {
      return _ref
          .read(openHumanClientProvider)
          .deleteConversationPermanently(c.id);
    }
    final how = await trashedRoomRemoval(c.id);
    if (how == null) return false;
    return removeTrashedRoom(c.id, how, drop: false);
  }

  /// Destroy one 1:1 conversation for good. Rooms take
  /// [removeTrashedRoom]: the conversation route cannot delete a room.
  Future<bool> destroy(String conversationId) async {
    final client = _ref.read(openHumanClientProvider);
    final ok = await client
        .deleteConversationPermanently(conversationId)
        .catchError((_) => false);
    if (!ok || !mounted) return false;

    state = state.copyWith(
      entries: state.entries.where((c) => c.id != conversationId).toList(),
    );
    return true;
  }

  /// What permanently deleting this trashed room means for me: the owner
  /// dissolves it, a member leaves it. `null` when the server cannot say
  /// (offline, or I am no longer in it).
  ///
  /// This is the one place that decides the semantics; change it here.
  Future<TrashedRoomRemoval?> trashedRoomRemoval(String roomId) async {
    final client = _ref.read(openHumanClientProvider);
    // The same "me" the owner controls use (roomOwnershipProvider).
    final me = _ref.read(myIdProvider);
    try {
      final room = await client.getRoom(roomId);
      final members = ((room['members'] as List?) ?? const [])
          .whereType<Map<String, dynamic>>();
      final mine = members.where((m) => me != null && memberId(m) == me);
      if (mine.isEmpty) return null;
      return mine.first['role'] == 'owner'
          ? TrashedRoomRemoval.dissolve
          : TrashedRoomRemoval.leave;
    } catch (e) {
      debugPrint('[Trash] room lookup failed: $e');
      return null;
    }
  }

  /// Permanently remove a trashed room.
  ///
  /// The server has no separate "dissolve" route: `POST /v1/rooms/:id/leave`
  /// from the owner revokes the room's keys, tells the members and deletes
  /// the room with its messages; from a member it only takes them out.
  /// `DELETE /v1/conversations/:id/permanent` must not be used for a room:
  /// it skips all of that and fails outright once the room ever had a
  /// caller key, which is why deleting a room from the trash used to do
  /// nothing.
  ///
  /// Trash is per member now (hidden for me alone), so leaving no longer
  /// affects anyone else; a member still takes it out of their own trash
  /// first, so rejoining later does not find it hidden.
  Future<bool> removeTrashedRoom(
    String roomId,
    TrashedRoomRemoval how, {
    bool drop = true,
  }) async {
    final client = _ref.read(openHumanClientProvider);
    try {
      if (how == TrashedRoomRemoval.leave) {
        await client.restoreConversation(roomId).catchError((_) => false);
      }
      final ok = await client.leaveRoom(roomId);
      if (!ok) return false;
    } catch (e) {
      debugPrint('[Trash] room removal failed: $e');
      return false;
    }
    if (drop && mounted) {
      state = state.copyWith(
        entries: state.entries.where((c) => c.id != roomId).toList(),
      );
    }
    return true;
  }
}

/// What permanently deleting a trashed room does (see
/// [TrashListNotifier.trashedRoomRemoval]).
enum TrashedRoomRemoval {
  /// I own it: the room goes for every member, messages included.
  dissolve,

  /// I am a member: I leave; everyone else keeps it.
  leave,
}

/// Whether a history row is a room. The type is authoritative; room ids
/// carry a `room_` prefix, which covers a row that came back without one.
bool isRoomEntry(oh.HistoryConversation c) =>
    c.isGroup || (c.type == null && c.id.startsWith('room_'));

/// Agent display names keyed by id, for whatever needs to look one up.
final agentNamesProvider = FutureProvider<Map<String, String>>((ref) async {
  final client = ref.watch(openHumanClientProvider);
  final conversations = await client.fetchConversations();
  return {
    for (final c in conversations)
      if (c.agentId != null) c.agentId!: c.agentName ?? c.agentId!,
  };
});

// ═══════════════════════════════════════════════════════════════
//  Server notices — the `error` event, in words a person reads
// ═══════════════════════════════════════════════════════════════

/// What to tell the person when the server turns a step down. `null`
/// for codes that need no word from us (the step is retried, or another
/// part of the screen already shows it).
String? serverNotice(String code, String message) {
  switch (code) {
    case 'not_a_member':
      return '你已不在此群聊中';
    case 'owner_only':
      return '仅群主可执行此操作';
    case 'tool_not_found':
      return '对方没有此工具';
    case 'target_not_found':
      return '对方不在线';
    case 'target_required':
      return '请选择要调用的成员';
    case 'queued':
      return '将在对方下次发送消息时送达';
    case 'serialize_failed':
      return '服务器错误';
    case 'bad_attachment':
      return '文件无法发送：文件不存在、已过期，或一次超过 10 个';
    default:
      return '操作未完成';
  }
}

/// Each `error` event the server sends, already in words.
final serverNoticeProvider = StreamProvider.autoDispose<String>((ref) {
  final client = ref.watch(openHumanClientProvider);
  return client.rawEvents
      .where((e) => e.eventType == 'error')
      .map((e) {
        final code = e.data['code'] as String? ?? '';
        final message = e.data['message'] as String? ?? '';
        return serverNotice(code, message);
      })
      .where((t) => t != null)
      .cast<String>();
});

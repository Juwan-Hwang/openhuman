/// Chat controller — one timeline per conversation, and everything I
/// send into it.
///
/// Only `message.received` creates timeline entries: those are what
/// people wrote. System events (`session.connected`, `capability.updated`,
/// `reply.delivered`, `error`) never become messages; they update state
/// shown elsewhere.
///
/// The visible [state] is the ACTIVE conversation's timeline, newest
/// first. Other conversations fill silently in their own buckets.
///
/// What I send:
///
/// * **Replies** go over the socket (`reply.send`). They show as
///   "发送中" until the send completes, "已发出" after, and "已送达" once
///   the server confirms the waiting tool got them (`reply.delivered`).
///   A send that fails stays in the timeline marked as failed, with a
///   retry, instead of silently disappearing.
/// * **Task answers** (a picture, a recording, a verdict…) go through
///   `POST /v1/seat/reply`, which takes the files and checks the answer
///   against the task the way the endpoint will; a refusal comes back
///   with its reason.
/// * **Files** (any time, in a 1:1 chat or a room) are uploaded to
///   `/v1/files` first, then sent by id: into a room with
///   `POST /v1/rooms/:id/messages`, in a 1:1 chat with
///   `POST /v1/seat/reply` (`file_ids`). They show at once with upload
///   progress; a send that fails stays marked with a retry that reuses
///   the files already uploaded.
/// * **Ending the turn** (`end.turn`) tells the other person's tool that
///   I am done for now, so their window stops waiting.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_chat_types/flutter_chat_types.dart' as types;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:openhuman_sdk_dart/openhuman.dart' as oh;

import '../../core/files_io.dart';
import '../../core/sdk_provider.dart';
import '../../core/tasks.dart';
import '../../core/room_tools.dart';
import 'message_adapter.dart';

/// Where a task stands, beyond what its card can work out from the clock.
class TaskOutcome {
  const TaskOutcome(this.state, {this.note});
  final TaskState state;

  /// The server's reason for a refusal, or what happened.
  final String? note;
}

/// Outcomes by the id of the message that carried the task.
final taskOutcomesProvider =
    StateProvider<Map<String, TaskOutcome>>((ref) => const {});

/// Conversations where I said I was done (`end.turn`). A new message
/// from the other side clears the mark.
final turnEndedProvider = StateProvider<Set<String>>((ref) => const {});

/// Why my message did not go out when the room no longer has me.
const String kNotAMember = '未发送：你已不在此群聊中';

/// Metadata key: the server's echo of this answer of mine arrived (its id).
const String kEcho = 'echo';

/// A stored file's id as the server writes it into an answer's text.
final RegExp _fileId = RegExp(r'file-[0-9a-zA-Z]{8,}');

class ChatController extends StateNotifier<List<types.Message>> {
  ChatController(this._ref) : super(const []) {
    _init();
  }

  final Ref _ref;

  StreamSubscription<oh.MessageReceivedData>? _messageSub;
  StreamSubscription<oh.OpenHumanEvent>? _rawEventSub;
  StreamSubscription<oh.ConnectionState>? _connSub;
  StreamSubscription<oh.AsyncInvocationCreatedData>? _asyncSub;
  StreamSubscription<oh.RoomDissolved>? _dissolvedSub;
  ProviderSubscription<String?>? _activeConvSub;

  bool _historyLoaded = false;

  /// Whether a connection has been seen before: every later arrival at
  /// `connected` is a reconnect, after which missed messages are fetched.
  bool _connectedOnce = false;

  /// The newest room_seq seen per room, to spot a push that skipped some.
  final oh.RoomSeqTracker _seq = oh.RoomSeqTracker();

  /// room_seq of a room message, seen on its raw event, by message id.
  final Map<String, int> _rawSeq = {};

  /// Conversations being filled in right now (one fetch each at a time).
  final Set<String> _filling = {};

  types.User _humanUser = const types.User(id: 'unknown');
  types.User get humanUser => _humanUser;

  /// Messages by conversation, newest first.
  final Map<String, List<types.Message>> _byConversation = {};

  /// Request shapes seen on raw events, by message id. The raw event is
  /// dispatched before the typed one, so the typed handler finds it here.
  final Map<String, Map<String, dynamic>> _requests = {};

  /// Files a message carries, seen on its raw event, by message id (the
  /// typed event does not carry them).
  final Map<String, List<oh.FileAttachment>> _rawFiles = {};

  /// A non-streaming request that went async leaves an invocation id; the
  /// reply must carry it to reach the parked caller.
  final Map<String, String> _invocations = {};

  void _init() {
    final client = _ref.read(openHumanClientProvider);
    final me = client.currentHuman ?? _ref.read(currentHumanProvider);
    if (me != null) {
      _humanUser = humanSessionToUser(me);
      // The greeting came before this controller existed (first launch:
      // it arrives on the sign-in screen). Publish what the SDK holds so
      // "is this me" works without waiting for the next reconnect. After
      // this provider's build, which may not modify another provider.
      if (client.currentHuman != null) {
        scheduleMicrotask(() {
          if (_ref.read(currentHumanProvider) == null) {
            _ref.read(currentHumanProvider.notifier).state =
                client.currentHuman;
          }
        });
      }
    }
    // Stored files in the timeline are read with my own key.
    FilesIo.fetchStored = client.fileContent;

    _messageSub = client.messages.listen(_onMessageReceived);
    _rawEventSub = client.rawEvents.listen(_onRawEvent);
    _asyncSub = client.asyncInvocations.listen(
      (a) => _invocations[a.conversationId] = a.invocationId,
    );
    _dissolvedSub = client.roomDissolutions.listen(_onDissolved);

    _activeConvSub = _ref.listen<String?>(
      activeConversationIdProvider,
      (prev, next) {
        if (next != null && next != prev) {
          final bucket = _byConversation[next];
          state = bucket != null
              ? List<types.Message>.unmodifiable(bucket)
              : const [];
          if (bucket == null || bucket.isEmpty) {
            unawaited(_loadMessages(next));
          }
        }
      },
    );

    _connSub = client.connectionState.listen((connState) {
      if (connState == oh.ConnectionState.connected) {
        unawaited(_loadHistory());
        // A reconnect: whatever was pushed while no socket was open (or
        // lost with the old one) is only on the server now.
        if (_connectedOnce) unawaited(catchUp());
        _connectedOnce = true;
      } else if (connState == oh.ConnectionState.reconnecting ||
          connState == oh.ConnectionState.disconnected ||
          connState == oh.ConnectionState.error) {
        // Refetch on the next connection, so what arrived while offline
        // is not missed.
        _historyLoaded = false;
      }
    });

    if (client.currentState == oh.ConnectionState.connected) {
      _connectedOnce = true;
      unawaited(_loadHistory());
    }
  }

  /// Fetch what may have been missed in the open conversation and in
  /// every room already loaded here, and merge it in.
  Future<void> catchUp() async {
    final active = _ref.read(activeConversationIdProvider);
    final ids = <String>{
      if (active != null) active,
      for (final e in _byConversation.entries)
        if (e.value.isNotEmpty && _isGroup(e.key)) e.key,
    };
    await Future.wait(ids.take(12).map((id) => backfill(id)));
  }

  /// Fill in [conversationId] from the server: a room after the newest
  /// seq seen (or [afterSeq]), a 1:1 from its recent history. Messages
  /// already shown are skipped, so this is safe to call any time.
  Future<void> backfill(String conversationId, {int? afterSeq}) async {
    if (!_filling.add(conversationId)) return;
    final client = _ref.read(openHumanClientProvider);
    try {
      List<oh.HistoryMessage> got;
      final after = afterSeq ?? _seq.lastSeen(conversationId);
      if (_isGroup(conversationId) && after != null) {
        try {
          got = await client.fetchRoomMessagesSince(
            conversationId,
            afterSeq: after,
          );
        } catch (_) {
          got = await client.fetchMessages(conversationId);
        }
      } else {
        got = await client.fetchMessages(conversationId);
      }
      if (!mounted) return;
      _merge(conversationId, got);
    } catch (e) {
      debugPrint('[Chat] backfill of $conversationId failed: $e');
    } finally {
      _filling.remove(conversationId);
    }
  }

  /// Put history messages that are not on screen yet into place.
  void _merge(String conversationId, List<oh.HistoryMessage> got) {
    if (got.isEmpty) return;
    final bucket = _byConversation.putIfAbsent(conversationId, () => []);
    final me = _humanUser.id;
    oh.HistoryMessage? newest;
    var missed = 0;
    var moved = false;
    for (final m in got) {
      final seq = m.roomSeq;
      if (seq != null) _seq.observe(conversationId, seq);
      if (_shown(bucket, m.id)) {
        if (seq != null && _placeEcho(bucket, m.id, seq)) moved = true;
        continue;
      }
      final mine = m.senderId == me;
      if (mine && _adoptEcho(bucket, _asReceived(m), m.attachments)) {
        if (seq != null) _placeEcho(bucket, m.id, seq);
        moved = true;
        continue;
      }
      if (mine) {
        // My own words, still drawn as a local copy: the server's copy
        // replaces it.
        final local = bucket.indexWhere(
          (x) =>
              x.id.startsWith('outgoing_') &&
              x is types.TextMessage &&
              x.text == m.text,
        );
        if (local >= 0) bucket.removeAt(local);
      }
      var built = historyMessageToMessages(m, humanUser: _humanUser);
      if (seq != null) {
        built = [
          for (final b in built)
            b.copyWith(metadata: {...?b.metadata, kRoomSeq: seq}),
        ];
      }
      _insertOrdered(bucket, built, seq: seq, at: m.createdAt);
      // History comes oldest first: the last one added is the newest.
      newest = m;
      if (!mine) missed++;
    }
    if (newest == null) {
      if (moved) _publish(conversationId);
      return;
    }
    _publish(conversationId);
    final list = _ref.read(conversationListProvider.notifier);
    list.applyLastMessage(conversationId, newest, me: me);
    if (missed > 0 &&
        _ref.read(activeConversationIdProvider) != conversationId) {
      list.addUnread(conversationId, missed);
    }
  }

  /// Whether a message (or one of its parts, or my echo of it) is shown.
  bool _shown(List<types.Message> bucket, String id) => bucket.any(
        (x) =>
            x.id == id ||
            x.id.startsWith('$id-') ||
            x.metadata?[kEcho] == id,
      );

  oh.MessageReceivedData _asReceived(oh.HistoryMessage m) =>
      oh.MessageReceivedData(
        conversationId: m.conversationId,
        messageId: m.id,
        senderId: m.senderId,
        senderType: m.senderType,
        senderName: m.senderName,
        text: m.text,
        images: m.images,
      );

  /// Insert [parts] (one message, oldest part first) into the newest-first
  /// [bucket] where it belongs: by room_seq when the room has them,
  /// otherwise by time.
  void _insertOrdered(
    List<types.Message> bucket,
    List<types.Message> parts, {
    int? seq,
    DateTime? at,
  }) {
    int? seqOf(types.Message x) {
      final v = x.metadata?[kRoomSeq];
      return v is int ? v : null;
    }

    final t = (at ?? DateTime.now()).millisecondsSinceEpoch;
    var i = -1;
    if (seq != null) {
      // Older in the room log goes below it. What has no seq (mine still
      // on its way or not sent, a notice) is placed by time, so a file I
      // sent never stays pinned under everything that came after it. A
      // tool card I am still filling in is not a message yet: it stays
      // under the timeline.
      i = bucket.indexWhere((x) {
        final s = seqOf(x);
        if (s != null) return s < seq;
        if (x.metadata?[kToolDraft] != null) return false;
        return (x.createdAt ?? 0) <= t;
      });
    } else {
      i = bucket.indexWhere((x) => (x.createdAt ?? 0) < t);
    }
    if (i < 0) i = bucket.length;
    bucket.insertAll(i, parts.reversed);
  }

  /// The room log numbered a message of mine already on screen (the parts
  /// carrying [echoId]): give them the seq and move them to that place in
  /// the log, so what was said after it lands below it. Returns whether
  /// anything moved.
  bool _placeEcho(List<types.Message> bucket, String echoId, int seq) {
    final parts = <types.Message>[];
    // Oldest first.
    for (var i = bucket.length - 1; i >= 0; i--) {
      final x = bucket[i];
      if (x.metadata?[kEcho] != echoId || x.metadata?[kRoomSeq] == seq) {
        continue;
      }
      bucket.removeAt(i);
      parts.add(x.copyWith(metadata: {...?x.metadata, kRoomSeq: seq}));
    }
    if (parts.isEmpty) return false;
    _insertOrdered(bucket, parts, seq: seq);
    return true;
  }

  Future<void> _loadHistory() async {
    final client = _ref.read(openHumanClientProvider);
    if (_historyLoaded) return;
    _historyLoaded = true;
    try {
      // One request for the list; messages are fetched when a
      // conversation is opened, so a slow link is not flooded.
      final conversations = await client.fetchConversations();
      if (conversations.isEmpty) return;
      conversations.sort((a, b) => b.sortKey.compareTo(a.sortKey));
      for (final conversation in conversations) {
        _byConversation.putIfAbsent(conversation.id, () => []);
      }
      final active = _ref.read(activeConversationIdProvider);
      final first = active ?? conversations.first.id;
      if (active == null) {
        _ref.read(activeConversationIdProvider.notifier).state = first;
      }
      await _loadMessages(first);
    } catch (e, st) {
      debugPrint('[Chat] history load failed: $e\n$st');
      _historyLoaded = false;
    }
  }

  Future<void> _loadMessages(String conversationId) async {
    final client = _ref.read(openHumanClientProvider);
    try {
      final messages = await client.fetchMessages(conversationId);
      final bucket = _byConversation.putIfAbsent(conversationId, () => []);
      if (bucket.isNotEmpty) return;
      for (final m in messages) {
        final seq = m.roomSeq;
        if (seq != null) _seq.observe(conversationId, seq);
        var built = historyMessageToMessages(m, humanUser: _humanUser);
        if (seq != null) {
          built = [
            for (final b in built)
              b.copyWith(metadata: {...?b.metadata, kRoomSeq: seq}),
          ];
        }
        bucket.insertAll(0, built.reversed);
      }
      _publish(conversationId);
      // The open conversation and its row must agree on whose turn it is.
      if (messages.isNotEmpty) {
        _ref.read(conversationListProvider.notifier).applyLastMessage(
              conversationId,
              messages.last,
              me: _ref.read(currentHumanProvider)?.id ??
                  client.currentHuman?.id,
            );
      }
    } catch (e, st) {
      debugPrint('[Chat] failed to load $conversationId: $e\n$st');
    }
  }

  void _publish(String conversationId) {
    if (_ref.read(activeConversationIdProvider) == conversationId) {
      state = List<types.Message>.unmodifiable(
        _byConversation[conversationId] ?? const [],
      );
    }
  }

  void _onRawEvent(oh.OpenHumanEvent event) {
    switch (event.eventType) {
      case 'session.connected':
        final human = _ref.read(openHumanClientProvider).currentHuman;
        if (human != null) {
          _humanUser = humanSessionToUser(human);
          _ref.read(currentHumanProvider.notifier).state = human;
        }
      case 'message.received':
        final r = event.data['request'];
        final id = event.data['message_id'];
        if (r is Map<String, dynamic> && id is String) _requests[id] = r;
        final files = oh.attachmentsIn(event.data);
        if (files.isNotEmpty && id is String) _rawFiles[id] = files;
        final seq = event.data['room_seq'];
        if (seq is int && id is String) {
          _rawSeq[id] = seq;
          // Arrived more than one past the last seen: the ones between
          // went out while this device had no socket. Fetch them.
          final gap = _seq.observe(event.conversationId, seq);
          if (gap != null) {
            unawaited(backfill(event.conversationId, afterSeq: gap));
          }
        }
      case 'reply.delivered':
        _onReplyDelivered(
          event.conversationId,
          event.data['delivered'] == true,
        );
      case 'error':
        if (event.data['code'] == 'not_a_member') {
          _onNotAMember(event.conversationId);
        }
    }
  }

  bool _isGroup(String conversationId) => _ref
      .read(conversationListProvider)
      .entries
      .any((c) => c.id == conversationId && c.isGroup);

  /// My newest message here that has not been confirmed yet.
  int _newestUnconfirmed(List<types.Message> bucket) => bucket.indexWhere(
        (m) =>
            m.author.id == _humanUser.id &&
            (m.status == types.Status.sent || m.status == types.Status.sending),
      );

  void _fail(String conversationId, String why) {
    final bucket = _byConversation[conversationId];
    if (bucket == null) return;
    final i = _newestUnconfirmed(bucket);
    if (i < 0) return;
    bucket[i] = bucket[i].copyWith(
      status: types.Status.error,
      metadata: {...?bucket[i].metadata, kFailure: why},
    );
    _ref.read(conversationListProvider.notifier).markFailed(conversationId);
    _publish(conversationId);
  }

  /// The server turned my message down: I am not in this room any more.
  /// It did not go out, and the room closes for me.
  void _onNotAMember(String conversationId) {
    _fail(conversationId, kNotAMember);
    _ref.read(conversationListProvider.notifier).markRemoved(conversationId);
  }

  /// The owner dissolved a room: if I have it open (or loaded), say so
  /// in its timeline, once.
  void _onDissolved(oh.RoomDissolved d) {
    final id = d.roomId;
    if (id.isEmpty) return;
    final bucket = _byConversation[id];
    final open = _ref.read(activeConversationIdProvider) == id;
    if (bucket == null && !open) return;
    final b = bucket ?? (_byConversation[id] = []);
    final mid = 'dissolved_$id';
    if (b.any((m) => m.id == mid)) return;
    b.insert(
      0,
      types.SystemMessage(
        id: mid,
        text: d.notice,
        createdAt: (d.dissolvedAt ?? DateTime.now()).millisecondsSinceEpoch,
      ),
    );
    _publish(id);
  }

  void _onMessageReceived(oh.MessageReceivedData data) {
    final files = _rawFiles.remove(data.messageId) ?? const [];
    final seq = _rawSeq.remove(data.messageId);
    var messages = messageReceivedToMessages(
      data,
      eventTimestamp: DateTime.now(),
      humanUser: _humanUser,
      request: _requests.remove(data.messageId),
      files: files,
    );
    if (seq != null) {
      messages = [
        for (final m in messages)
          m.copyWith(metadata: {...?m.metadata, kRoomSeq: seq}),
      ];
    }
    final bucket = _byConversation.putIfAbsent(data.conversationId, () => []);
    if (_shown(bucket, data.messageId)) {
      // My files, confirmed by the post before this push: now in their
      // place in the room log.
      if (seq != null && _placeEcho(bucket, data.messageId, seq)) {
        _publish(data.conversationId);
      }
      return;
    }

    final mine = data.senderId == _humanUser.id;
    if (mine && _adoptEcho(bucket, data, files)) {
      // My answer, already on screen: it stays as drawn, now confirmed,
      // and takes its place in the room log.
      if (seq != null) _placeEcho(bucket, data.messageId, seq);
      _publish(data.conversationId);
      return;
    }
    if (mine) {
      // The server echoes my own replies back: drop the local copy.
      bucket.removeWhere(
        (m) =>
            m.id.startsWith('outgoing_') &&
            m is types.TextMessage &&
            m.text == data.text,
      );
      // A tool call I sent from a card: the room's copy takes its place.
      final call = roomToolCallOf(data.text);
      if (call != null) {
        bucket.removeWhere((m) {
          final d = m.metadata?[kToolDraft];
          return d is Map && d['invocation'] == call.invocationId;
        });
      }
    } else {
      // They wrote again: the turn is open again.
      final ended = _ref.read(turnEndedProvider);
      if (ended.contains(data.conversationId)) {
        _ref.read(turnEndedProvider.notifier).state = {...ended}
          ..remove(data.conversationId);
      }
    }

    if (seq != null) {
      // In room-log order, in case missed ones were filled in meanwhile.
      _insertOrdered(bucket, messages, seq: seq);
    } else {
      bucket.insertAll(0, messages.reversed);
    }

    final active = _ref.read(activeConversationIdProvider);
    if (active == null) {
      _ref.read(activeConversationIdProvider.notifier).state =
          data.conversationId;
      state = List<types.Message>.unmodifiable(bucket);
      return;
    }
    _publish(data.conversationId);
  }

  /// The server's copy of an answer or files I sent (its files come back
  /// as attachments, `[文件]` lines, file ids or links): mark the bubbles
  /// already showing it as delivered instead of drawing it a second
  /// time. Returns whether it was one.
  bool _adoptEcho(
    List<types.Message> bucket,
    oh.MessageReceivedData data, [
    List<oh.FileAttachment> attached = const [],
  ]) {
    final (lined, named) = oh.parseFileLines(data.text);
    final words = lined
        .replaceAll(_fileId, '')
        .replaceAll('[图片]', '')
        .trim();
    final hasFiles = data.images.isNotEmpty ||
        attached.isNotEmpty ||
        named.isNotEmpty ||
        _fileId.hasMatch(data.text);
    final seen = <String>{};
    // Oldest first: echoes come back in the order the answers went.
    for (final m in bucket.reversed) {
      final g = m.metadata?[kAnswerGroup];
      if (g is! String || m.metadata?[kEcho] != null || !seen.add(g)) {
        continue;
      }
      final parts = [
        for (final x in bucket)
          if (x.metadata?[kAnswerGroup] == g) x,
      ];
      final text = parts
          .whereType<types.TextMessage>()
          .map((t) => t.text.trim())
          .join();
      final files = parts.length - parts.whereType<types.TextMessage>().length;
      if (text != words || (files > 0) != hasFiles) continue;
      for (var i = 0; i < bucket.length; i++) {
        if (bucket[i].metadata?[kAnswerGroup] != g) continue;
        bucket[i] = bucket[i].copyWith(
          status: types.Status.delivered,
          metadata: {...?bucket[i].metadata, kEcho: data.messageId}
            ..remove(kFailure)
            ..remove(kProgress),
        );
      }
      _answers.remove(g);
      _fileJobs.remove(g);
      return true;
    }
    return false;
  }

  /// `reply.delivered`: my newest "已发出" reply here reached them — or,
  /// in a room, `delivered: false` means the room did not take it.
  void _onReplyDelivered(String conversationId, bool delivered) {
    if (!delivered) {
      // In a 1:1 chat false only means nobody was waiting: it is queued
      // for their next request, and stays "已发送".
      if (_isGroup(conversationId)) _fail(conversationId, '未发送');
      return;
    }
    final bucket = _byConversation[conversationId];
    if (bucket == null) return;
    for (var i = 0; i < bucket.length; i++) {
      final msg = bucket[i];
      if (msg.author.id == _humanUser.id && msg.status == types.Status.sent) {
        bucket[i] = msg.copyWith(status: types.Status.delivered);
        break;
      }
    }
    _publish(conversationId);
  }

  String? _conversationForSend() {
    final client = _ref.read(openHumanClientProvider);
    return _ref.read(activeConversationIdProvider) ??
        (client.activeConversations.isNotEmpty
            ? client.activeConversations.first
            : null);
  }

  void _replace(String conversationId, String id,
      types.Message Function(types.Message) f) {
    final bucket = _byConversation[conversationId];
    if (bucket == null) return;
    final i = bucket.indexWhere((m) => m.id == id);
    if (i < 0) return;
    bucket[i] = f(bucket[i]);
    _publish(conversationId);
  }

  /// Send a reply. Returns false when there is nowhere to send it.
  bool sendReply(String text) {
    if (text.trim().isEmpty) return false;
    final conversationId = _conversationForSend();
    if (conversationId == null) return false;
    // A room I was removed from takes nothing.
    if (_ref.read(removedRoomsProvider).contains(conversationId)) return false;
    final tempId = 'outgoing_${DateTime.now().microsecondsSinceEpoch}';
    final bucket = _byConversation.putIfAbsent(conversationId, () => []);
    bucket.insert(
      0,
      buildOutgoingTextMessage(
        text: text,
        humanUser: _humanUser,
        messageId: tempId,
      ),
    );
    _publish(conversationId);
    _ref
        .read(conversationListProvider.notifier)
        .markAnswered(conversationId, text);
    _deliver(conversationId, tempId, text);
    return true;
  }

  void _deliver(String conversationId, String id, String text) {
    final client = _ref.read(openHumanClientProvider);
    final inv = _invocations.remove(conversationId);
    Future<void> send() async =>
        client.sendReply(conversationId, text, invocationId: inv);
    final list = _ref.read(conversationListProvider.notifier);
    send().then(
      (_) {
        _replace(
          conversationId,
          id,
          // The server may already have answered (delivered, or turned
          // it down) before the socket write resolved.
          (m) => m.status == types.Status.delivered ||
                  m.status == types.Status.error
              ? m
              : m.copyWith(status: types.Status.sent),
        );
        final settled = _byConversation[conversationId]
            ?.where((m) => m.id == id)
            .firstOrNull;
        if (settled?.status != types.Status.error) {
          list.markSent(conversationId);
        }
      },
      onError: (Object e) {
        debugPrint('[Chat] send failed: $e');
        if (inv != null) _invocations[conversationId] = inv;
        list.markFailed(conversationId);
        _replace(
          conversationId,
          id,
          (m) => m.copyWith(
            status: types.Status.error,
            metadata: {...?m.metadata, kFailure: _why(e)},
          ),
        );
      },
    );
  }

  String _why(Object e) {
    final t = e.toString();
    if (t.contains('not connected') || t.contains('StateError')) {
      return '未连接，无法发送';
    }
    return '未发送';
  }

  /// Send a failed reply again.
  void retry(String messageId) {
    final conversationId = _conversationForSend();
    if (conversationId == null) return;
    final bucket = _byConversation[conversationId];
    final m = bucket?.where((m) => m.id == messageId).firstOrNull;
    final group = m?.metadata?[kAnswerGroup];
    if (group is String) {
      _retryAnswer(group);
      return;
    }
    if (m is! types.TextMessage) return;
    _replace(
      conversationId,
      messageId,
      (m) => m.copyWith(
        status: types.Status.sending,
        metadata: {...?m.metadata}..remove(kFailure),
      ),
    );
    _deliver(conversationId, messageId, m.text);
  }

  /// Open a tool call card in a room's timeline, for [tool] (its
  /// declaration: name, description, schema when known) on the caller
  /// session [target]. The card holds the form; nothing is sent yet.
  String addToolDraft(
    String roomId, {
    required Map<String, dynamic> tool,
    String? target,
    String? callerName,
  }) {
    final id = 'tooldraft_${DateTime.now().microsecondsSinceEpoch}';
    final bucket = _byConversation.putIfAbsent(roomId, () => []);
    bucket.insert(
      0,
      types.TextMessage(
        author: _humanUser,
        createdAt: DateTime.now().millisecondsSinceEpoch,
        id: id,
        text: '',
        metadata: {
          kToolDraft: {
            'room': roomId,
            'tool': tool,
            'target': target,
            'caller': callerName,
          },
        },
      ),
    );
    _publish(roomId);
    return id;
  }

  /// The card's call went out as [invocationId].
  void markToolDraftSent(String roomId, String draftId, String invocationId) {
    _replace(roomId, draftId, (m) {
      final d = Map<String, dynamic>.from(m.metadata?[kToolDraft] as Map);
      d['invocation'] = invocationId;
      return m.copyWith(metadata: {...?m.metadata, kToolDraft: d});
    });
  }

  /// Close a card that was never sent.
  void removeToolDraft(String roomId, String draftId) {
    _byConversation[roomId]?.removeWhere((m) => m.id == draftId);
    _publish(roomId);
  }

  /// Tell the other person's tool I am done for now (`end.turn`).
  bool endTurn() {
    final conversationId = _conversationForSend();
    if (conversationId == null) return false;
    try {
      _ref.read(openHumanClientProvider).endTurn(conversationId);
    } catch (e) {
      debugPrint('[Chat] end.turn failed: $e');
      return false;
    }
    _ref.read(turnEndedProvider.notifier).state = {
      ..._ref.read(turnEndedProvider),
      conversationId,
    };
    _ref.read(conversationListProvider.notifier).markTurnEnded(conversationId);
    return true;
  }

  /// Undo [endTurn] locally (keep replying into the same turn).
  void reopenTurn() {
    final conversationId = _conversationForSend();
    if (conversationId == null) return;
    _ref.read(turnEndedProvider.notifier).state = {
      ..._ref.read(turnEndedProvider),
    }..remove(conversationId);
    _ref
        .read(conversationListProvider.notifier)
        .markTurnEnded(conversationId, ended: false);
  }

  void _setOutcome(String taskMessageId, TaskOutcome o) {
    _ref.read(taskOutcomesProvider.notifier).state = {
      ..._ref.read(taskOutcomesProvider),
      taskMessageId: o,
    };
  }

  /// Answers on their way or that failed, by answer group, so a failed
  /// one can be sent again as it was.
  final Map<String, _AnswerJob> _answers = {};

  /// Tasks with an answer in flight: a second send waits for the first.
  final Set<String> _answering = {};

  /// Answer the task carried by [taskMessageId]: [text] and [files], or
  /// a decline (text only, which the task contract reads as a refusal).
  ///
  /// The answer is checked here first (see `checkAnswer`), then by the
  /// server; a refusal keeps the task open with the reason. It shows in
  /// the timeline the moment it is sent (files as 上传中…); a send that
  /// fails stays there as 发送失败 with a retry.
  Future<TaskOutcome> answerTask({
    required String taskMessageId,
    required ApiTask task,
    String text = '',
    List<OutgoingFile> files = const [],
    bool decline = false,
  }) async {
    final conversationId = _conversationForSend();
    if (conversationId == null) {
      return const TaskOutcome(TaskState.failed, note: '未选择对话');
    }
    // The same answer is already on its way: do not send it twice.
    if (_answering.contains(taskMessageId)) {
      return const TaskOutcome(TaskState.sending, note: '正在发送，请稍候');
    }
    if (!decline) {
      final check = checkAnswer(task, text, [for (final f in files) f.draft]);
      if (!check.ok) {
        return TaskOutcome(TaskState.open, note: check.error);
      }
    }
    final body = decline && text.trim().isEmpty ? '无法完成此请求。' : text.trim();

    // Show my answer at once, the way it will read to them.
    final stamp = DateTime.now().microsecondsSinceEpoch;
    final group = 'answer_$stamp';
    final bucket = _byConversation.putIfAbsent(conversationId, () => []);
    // An earlier try at this answer that failed gives way to this one.
    for (final j in _answers.values.where((j) => j.taskMessageId == taskMessageId).toList()) {
      bucket.removeWhere((m) => j.ids.contains(m.id));
      _answers.remove(j.group);
    }
    final ids = <String>[];
    final now = DateTime.now().millisecondsSinceEpoch;
    for (var i = 0; i < files.length; i++) {
      final f = files[i];
      final mime = f.mime ?? mimeForName(f.name);
      final uri = 'data:$mime;base64,${base64Encode(f.bytes)}';
      final id = 'outgoing_${stamp}_f$i';
      ids.add(id);
      final meta = {kAnswerOf: taskMessageId, kAnswerGroup: group};
      bucket.insert(
        0,
        mediaOf(mime: mime, name: f.name) == AnswerMedia.image
            ? types.ImageMessage(
                author: _humanUser,
                createdAt: now,
                id: id,
                uri: uri,
                name: f.name,
                size: f.bytes.length,
                status: types.Status.sending,
                metadata: meta,
              )
            : types.FileMessage(
                author: _humanUser,
                createdAt: now,
                id: id,
                uri: uri,
                name: f.name,
                mimeType: mime,
                size: f.bytes.length,
                status: types.Status.sending,
                metadata: meta,
              ),
      );
    }
    if (body.isNotEmpty) {
      final id = 'outgoing_${stamp}_t';
      ids.add(id);
      final m = buildOutgoingTextMessage(
        text: body,
        humanUser: _humanUser,
        messageId: id,
        answerOf: taskMessageId,
      );
      bucket.insert(
        0,
        m.copyWith(metadata: {...?m.metadata, kAnswerGroup: group}),
      );
    }
    final job = _AnswerJob(
      group: group,
      conversationId: conversationId,
      taskMessageId: taskMessageId,
      body: body,
      files: files,
      decline: decline,
      ids: ids,
    );
    _answers[group] = job;
    _publish(conversationId);
    return _sendAnswer(job);
  }

  Future<TaskOutcome> _sendAnswer(_AnswerJob job) async {
    final conversationId = job.conversationId;
    final ids = job.ids;
    _answering.add(job.taskMessageId);
    _setOutcome(job.taskMessageId, const TaskOutcome(TaskState.sending));

    void mark(types.Status s, [String? why]) {
      for (final id in ids) {
        _replace(
          conversationId,
          id,
          (m) {
            // Echoed back already: the server has it, whatever the
            // request itself said afterwards.
            if (m.metadata?[kEcho] != null) return m;
            final meta = {...?m.metadata}..remove(kProgress);
            if (why != null) {
              meta[kFailure] = why;
            } else {
              meta.remove(kFailure);
            }
            return m.copyWith(status: s, metadata: meta);
          },
        );
      }
    }

    // Let the bubbles paint before the files are encoded and sent.
    await _nextFrame();

    var shown = -1;
    try {
      final r = await _ref.read(openHumanClientProvider).answer(
            conversationId,
            text: job.body,
            attachments: [
              for (final f in job.files)
                oh.ReplyAttachment(
                  name: f.name,
                  bytes: f.bytes,
                  mime: f.mime ?? mimeForName(f.name),
                ),
            ],
            invocationId: _invocations.remove(conversationId),
            onProgress: job.files.isEmpty
                ? null
                : (sent, total) {
                    if (total <= 0) return;
                    final pct = (sent * 100 / total).floor();
                    if (pct == shown) return;
                    shown = pct;
                    for (final id in ids) {
                      _replace(
                        conversationId,
                        id,
                        (m) => m.status == types.Status.sending
                            ? m.copyWith(
                                metadata: {...?m.metadata, kProgress: pct / 100},
                              )
                            : m,
                      );
                    }
                  },
          );
      final TaskOutcome out;
      if (!r.ok) {
        // Refused: take my answer back out, keep the task open with the
        // server's reason (sending the same again would be refused again).
        _byConversation[conversationId]?.removeWhere((m) => ids.contains(m.id));
        _answers.remove(job.group);
        _publish(conversationId);
        out = TaskOutcome(
          TaskState.open,
          note: r.errorCode == 'bad_answer'
              ? '服务器拒绝：${r.errorMessage ?? '格式不对'}'
              : (r.errorMessage ?? '未发送'),
        );
      } else if (r.abandoned) {
        _answers.remove(job.group);
        mark(types.Status.error, '对方已离开，未送达');
        out = const TaskOutcome(
          TaskState.expired,
          note: '对方已离开，回复未送达。',
        );
      } else {
        _answers.remove(job.group);
        mark(types.Status.delivered);
        out = TaskOutcome(
            job.decline ? TaskState.declined : TaskState.answered);
        _ref
            .read(conversationListProvider.notifier)
            .markAnswered(conversationId, job.body.isEmpty ? '[文件]' : job.body);
      }
      _setOutcome(job.taskMessageId, out);
      return out;
    } catch (e) {
      debugPrint('[Chat] task answer failed: $e');
      // It did not go out: it stays where it was, marked, with a retry.
      mark(types.Status.error, '发送失败：${_short(e)}');
      _ref.read(conversationListProvider.notifier).markFailed(conversationId);
      final out = TaskOutcome(TaskState.open, note: '未发送：${_short(e)}');
      _setOutcome(job.taskMessageId, out);
      return out;
    } finally {
      _answering.remove(job.taskMessageId);
    }
  }

  /// Files (with words) on their way or that failed, by answer group.
  final Map<String, _FileJob> _fileJobs = {};

  /// File sends in flight, by group: a retry waits for the try running.
  final Set<String> _fileSending = {};

  /// Send [files] (with [text], which may be empty) into the open
  /// conversation, at any time: uploaded first, then sent by id. Shows at
  /// once with upload progress; a send that fails stays marked with a
  /// retry. Completes with whether it went out.
  Future<bool> sendWithFiles(String text, List<OutgoingFile> files) async {
    if (files.isEmpty) return sendReply(text);
    final conversationId = _conversationForSend();
    if (conversationId == null) return false;
    if (_ref.read(removedRoomsProvider).contains(conversationId) ||
        _ref.read(dissolvedRoomsProvider).containsKey(conversationId)) {
      return false;
    }
    final body = text.trim();
    final stamp = DateTime.now().microsecondsSinceEpoch;
    final group = 'files_$stamp';
    final bucket = _byConversation.putIfAbsent(conversationId, () => []);
    final ids = <String>[];
    final now = DateTime.now().millisecondsSinceEpoch;
    final meta = {kAnswerGroup: group};
    for (var i = 0; i < files.length; i++) {
      final f = files[i];
      final mime = f.mime ?? mimeForName(f.name);
      final uri = 'data:$mime;base64,${base64Encode(f.bytes)}';
      final id = 'outgoing_${stamp}_f$i';
      ids.add(id);
      bucket.insert(
        0,
        mediaOf(mime: mime, name: f.name) == AnswerMedia.image
            ? types.ImageMessage(
                author: _humanUser,
                createdAt: now,
                id: id,
                uri: uri,
                name: f.name,
                size: f.bytes.length,
                status: types.Status.sending,
                metadata: {...meta},
              )
            : types.FileMessage(
                author: _humanUser,
                createdAt: now,
                id: id,
                uri: uri,
                name: f.name,
                mimeType: mime,
                size: f.bytes.length,
                status: types.Status.sending,
                metadata: {...meta},
              ),
      );
    }
    if (body.isNotEmpty) {
      final id = 'outgoing_${stamp}_t';
      ids.add(id);
      final m = buildOutgoingTextMessage(
        text: body,
        humanUser: _humanUser,
        messageId: id,
      );
      bucket.insert(0, m.copyWith(metadata: {...meta}));
    }
    final job = _FileJob(
      group: group,
      conversationId: conversationId,
      room: _isGroup(conversationId),
      body: body,
      files: List.of(files),
      ids: ids,
    );
    _fileJobs[group] = job;
    _publish(conversationId);
    _ref.read(conversationListProvider.notifier).markAnswered(
          conversationId,
          roomPreview(body.isEmpty ? '' : body,
              files: [
                for (final f in files)
                  oh.FileAttachment(fileId: '-', filename: f.name),
              ]),
        );
    return _sendFiles(job);
  }

  Future<bool> _sendFiles(_FileJob job) async {
    final conversationId = job.conversationId;
    final ids = job.ids;
    final list = _ref.read(conversationListProvider.notifier);
    _fileSending.add(job.group);

    void mark(types.Status s, {String? why, String? echo}) {
      for (final id in ids) {
        _replace(conversationId, id, (m) {
          // Echoed back already: the server has it.
          if (m.metadata?[kEcho] != null) return m;
          final meta = {...?m.metadata}..remove(kProgress);
          if (why != null) {
            meta[kFailure] = why;
          } else {
            meta.remove(kFailure);
          }
          if (echo != null) meta[kEcho] = echo;
          return m.copyWith(status: s, metadata: meta);
        });
      }
    }

    void progress(double p) {
      for (final id in ids) {
        _replace(
          conversationId,
          id,
          (m) => m.status == types.Status.sending
              ? m.copyWith(metadata: {...?m.metadata, kProgress: p})
              : m,
        );
      }
    }

    // Let the bubbles paint before the files are read and sent.
    await _nextFrame();

    final client = _ref.read(openHumanClientProvider);
    String? inv;
    try {
      // Upload what is not on the server yet (a retry skips the rest).
      var total = 0;
      for (var i = 0; i < job.files.length; i++) {
        if (job.fileIds[i] == null) total += job.files[i].bytes.length;
      }
      var done = 0;
      var shown = -1;
      for (var i = 0; i < job.files.length; i++) {
        if (job.fileIds[i] != null) continue;
        final f = job.files[i];
        final info = await client.uploadFile(
          f.name,
          f.bytes,
          mime: f.mime ?? mimeForName(f.name),
          onProgress: (sent, of) {
            if (total <= 0) return;
            final pct = ((done + sent) * 100 / total).floor().clamp(0, 100);
            if (pct == shown) return;
            shown = pct;
            progress(pct / 100);
          },
        );
        job.fileIds[i] = info.id;
        done += f.bytes.length;
      }
      final fileIds = [for (final id in job.fileIds) id!];

      if (job.room) {
        final r = await client.postRoomMessage(
          conversationId,
          text: job.body,
          fileIds: fileIds,
        );
        final echo = r['id'];
        mark(types.Status.delivered, echo: echo is String ? echo : null);
        final seq = r['room_seq'];
        if (echo is String && seq is int) {
          final gap = _seq.observe(conversationId, seq);
          final bucket = _byConversation[conversationId];
          if (bucket != null && _placeEcho(bucket, echo, seq)) {
            _publish(conversationId);
          }
          if (gap != null) unawaited(backfill(conversationId, afterSeq: gap));
        }
      } else {
        // The same way a written reply goes: into the open turn, which
        // stays open, reaching a parked request when there is one.
        inv = _invocations.remove(conversationId);
        final r = await client.answer(
          conversationId,
          text: job.body,
          fileIds: fileIds,
          endTurn: false,
          invocationId: inv,
        );
        if (!r.ok) {
          if (inv != null) _invocations[conversationId] = inv;
          final why = r.errorCode == 'bad_attachment'
              ? serverNotice('bad_attachment', '')!
              : r.errorCode == 'not_a_member'
                  ? kNotAMember
                  : '未发送';
          mark(types.Status.error, why: why);
          list.markFailed(conversationId);
          return false;
        }
        mark(r.live ? types.Status.delivered : types.Status.sent);
      }
      _fileJobs.remove(job.group);
      list.markSent(conversationId);
      return true;
    } catch (e) {
      debugPrint('[Chat] file send failed: $e');
      if (inv != null) _invocations[conversationId] = inv;
      final reason = e.toString();
      if (reason.contains('not_a_member')) {
        mark(types.Status.error, why: kNotAMember);
        list.markFailed(conversationId);
        list.markRemoved(conversationId);
      } else if (reason.contains('bad_attachment')) {
        mark(types.Status.error, why: serverNotice('bad_attachment', '')!);
        list.markFailed(conversationId);
      } else {
        mark(types.Status.error, why: '发送失败：${_short(e)}');
        list.markFailed(conversationId);
      }
      return false;
    } finally {
      _fileSending.remove(job.group);
    }
  }

  /// Send a failed answer again, as it was.
  bool _retryAnswer(String group) {
    final files = _fileJobs[group];
    if (files != null) {
      if (_fileSending.contains(group)) return false;
      if (_ref.read(removedRoomsProvider).contains(files.conversationId)) {
        return false;
      }
      for (final id in files.ids) {
        _replace(
          files.conversationId,
          id,
          (m) => m.copyWith(
            status: types.Status.sending,
            metadata: {...?m.metadata}..remove(kFailure),
          ),
        );
      }
      unawaited(_sendFiles(files));
      return true;
    }
    final job = _answers[group];
    if (job == null || _answering.contains(job.taskMessageId)) return false;
    for (final id in job.ids) {
      _replace(
        job.conversationId,
        id,
        (m) => m.copyWith(
          status: types.Status.sending,
          metadata: {...?m.metadata}..remove(kFailure),
        ),
      );
    }
    unawaited(_sendAnswer(job));
    return true;
  }

  /// Waits for the frame that shows what was just published (bounded, so
  /// it never stalls where no frames are drawn).
  Future<void> _nextFrame() async {
    try {
      final binding = WidgetsBinding.instance;
      binding.scheduleFrame();
      await Future.any([
        binding.endOfFrame,
        Future<void>.delayed(const Duration(milliseconds: 100)),
      ]);
    } catch (_) {
      // No binding (plain unit tests): nothing to wait for.
    }
  }

  String _short(Object e) {
    final t = e.toString();
    if (t.contains('before connect')) return '未连接服务器';
    if (t.contains('SocketException') || t.contains('Connection')) {
      return '无法连接网络';
    }
    if (t.contains('Timeout')) return '超时';
    return '出现错误';
  }

  @override
  void dispose() {
    _messageSub?.cancel();
    _rawEventSub?.cancel();
    _connSub?.cancel();
    _asyncSub?.cancel();
    _dissolvedSub?.cancel();
    _activeConvSub?.close();
    super.dispose();
  }
}

/// One answer I sent: what it held, so a failed one goes again as it was.
class _AnswerJob {
  _AnswerJob({
    required this.group,
    required this.conversationId,
    required this.taskMessageId,
    required this.body,
    required this.files,
    required this.decline,
    required this.ids,
  });
  final String group;
  final String conversationId;
  final String taskMessageId;
  final String body;
  final List<OutgoingFile> files;
  final bool decline;

  /// The timeline entries showing it.
  final List<String> ids;
}

/// Files (and words) I sent outside any task: kept so a failed send goes
/// again as it was, reusing what already uploaded.
class _FileJob {
  _FileJob({
    required this.group,
    required this.conversationId,
    required this.room,
    required this.body,
    required this.files,
    required this.ids,
  }) : fileIds = List<String?>.filled(files.length, null);
  final String group;
  final String conversationId;
  final bool room;
  final String body;
  final List<OutgoingFile> files;

  /// The stored id of each file once uploaded.
  final List<String?> fileIds;

  /// The timeline entries showing it.
  final List<String> ids;
}

final chatControllerProvider =
    StateNotifierProvider<ChatController, List<types.Message>>((ref) {
  return ChatController(ref);
});

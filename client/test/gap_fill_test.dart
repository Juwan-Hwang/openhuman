// Messages sent while this device had no socket are fetched and merged:
// after a reconnect, and when a room push skips past the last seq seen.
// Nothing is shown twice and a room stays in room-log order. A
// conversation the list has never seen shows up with its unread mark.

import 'dart:async';

import 'package:flutter_chat_types/flutter_chat_types.dart' as types;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openhuman_client/core/sdk_provider.dart';
import 'package:openhuman_client/features/chat/chat_controller.dart';
import 'package:openhuman_sdk_dart/openhuman.dart' as oh;

import 'visual/harness.dart';

Future<void> _settle() async {
  for (var i = 0; i < 8; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

oh.HistoryMessage _rm(int seq, String text, {String who = 'hum_bob'}) =>
    oh.HistoryMessage(
      id: 'msg_r$seq',
      conversationId: 'room_1',
      senderId: who,
      senderType: 'human',
      senderName: who == 'hum_me' ? '黄治文' : '小明',
      text: text,
      createdAt: DateTime.utc(2026, 12, 9, 4, 13, seq),
      roomSeq: seq,
    );

/// The harness client with a socket a test can drop and bring back, and
/// a server log a test can grow behind its back.
class _GapClient extends FakeClient {
  final states = StreamController<oh.ConnectionState>.broadcast();
  oh.ConnectionState state = oh.ConnectionState.connected;

  @override
  oh.ConnectionState get currentState => state;
  @override
  Stream<oh.ConnectionState> get connectionState => states.stream;

  void go(oh.ConnectionState s) {
    state = s;
    states.add(s);
  }

  /// The room log on the server.
  final room = <oh.HistoryMessage>[_rm(1, '1'), _rm(2, '对方的')];

  /// 1:1 messages on the server, by conversation.
  final direct = <String, List<oh.HistoryMessage>>{};

  final roomSince = <int>[];
  int listFetches = 0;
  List<oh.HistoryConversation> extraConversations = [];

  @override
  Future<List<oh.HistoryMessage>> fetchMessages(
    String conversationId, {
    int limit = 100,
  }) async {
    if (conversationId == 'room_1') return List.of(room);
    final d = direct[conversationId];
    if (d != null) return List.of(d);
    return super.fetchMessages(conversationId, limit: limit);
  }

  @override
  Future<List<oh.HistoryMessage>> fetchRoomMessagesSince(
    String roomId, {
    int afterSeq = 0,
    int limit = 200,
  }) async {
    roomSince.add(afterSeq);
    return [for (final m in room) if ((m.roomSeq ?? 0) > afterSeq) m];
  }

  @override
  Future<List<oh.HistoryConversation>> fetchConversations({
    int limit = 50,
  }) async {
    listFetches++;
    return [...extraConversations, ...await super.fetchConversations()];
  }

  /// A push as the socket delivers it: raw event first, then typed.
  void push(oh.HistoryMessage m, {bool withSeq = true}) {
    raw.add(oh.OpenHumanEvent(
      eventId: 'evt_${m.id}',
      eventType: 'message.received',
      conversationId: m.conversationId,
      timestamp: DateTime.now(),
      data: {
        'message_id': m.id,
        'sender_id': m.senderId,
        'sender_type': m.senderType,
        'sender_name': m.senderName,
        'text': m.text,
        if (withSeq && m.roomSeq != null) 'room_seq': m.roomSeq,
      },
    ));
    msgs.add(oh.MessageReceivedData(
      conversationId: m.conversationId,
      messageId: m.id,
      senderId: m.senderId,
      senderType: m.senderType,
      senderName: m.senderName,
      text: m.text,
    ));
  }
}

Future<(_GapClient, ProviderContainer)> _open(String conv) async {
  final fake = _GapClient();
  final c = ProviderContainer(overrides: [
    openHumanClientProvider.overrideWithValue(fake),
    currentHumanProvider.overrideWith(
      (ref) => const oh.HumanSession(id: 'hum_me', displayName: '黄治文'),
    ),
  ]);
  addTearDown(c.dispose);
  c.read(chatControllerProvider);
  await c.read(conversationListProvider.notifier).retry();
  c.read(activeConversationIdProvider.notifier).state = conv;
  await _settle();
  return (fake, c);
}

List<String> _texts(ProviderContainer c) => [
      for (final m in c.read(chatControllerProvider))
        if (m is types.TextMessage) m.text,
    ];

void main() {
  test('a room push that skips seqs fetches the missing ones, in order',
      () async {
    final (fake, c) = await _open('room_1');
    expect(_texts(c), ['对方的', '1']);

    // Seq 3 went out while this phone was between sockets.
    fake.room.add(_rm(3, '测试', who: 'hum_hark'));
    fake.room.add(_rm(4, '2'));
    fake.push(fake.room.last);
    await _settle();

    expect(fake.roomSince, [2], reason: 'asks for what follows seq 2');
    expect(_texts(c), ['2', '测试', '对方的', '1']);
  });

  test('a room push right after the last seen fetches nothing', () async {
    final (fake, c) = await _open('room_1');
    fake.room.add(_rm(3, '下一句'));
    fake.push(fake.room.last);
    await _settle();
    expect(fake.roomSince, isEmpty);
    expect(_texts(c), ['下一句', '对方的', '1']);
  });

  test('a reconnect fetches what the open room missed, without duplicates',
      () async {
    final (fake, c) = await _open('room_1');
    fake.go(oh.ConnectionState.reconnecting);
    await _settle();
    fake.room.add(_rm(3, '测试', who: 'hum_hark'));
    fake.go(oh.ConnectionState.connected);
    await _settle();
    expect(_texts(c), ['测试', '对方的', '1']);

    // The same message arriving live afterwards is not drawn again, and a
    // second reconnect with nothing new changes nothing.
    fake.push(fake.room.last);
    fake.go(oh.ConnectionState.reconnecting);
    fake.go(oh.ConnectionState.connected);
    await _settle();
    expect(_texts(c), ['测试', '对方的', '1']);
  });

  test('a reconnect fetches what the open 1:1 missed', () async {
    final fake0 = _GapClient();
    fake0.direct['cnv_lin'] = [
      oh.HistoryMessage(
        id: 'msg_a',
        conversationId: 'cnv_lin',
        senderId: 'agt_lin',
        senderType: 'agent',
        text: '在吗',
        createdAt: DateTime.utc(2026, 12, 9, 4),
      ),
    ];
    final c = ProviderContainer(overrides: [
      openHumanClientProvider.overrideWithValue(fake0),
      currentHumanProvider.overrideWith(
        (ref) => const oh.HumanSession(id: 'hum_me', displayName: '黄治文'),
      ),
    ]);
    addTearDown(c.dispose);
    c.read(chatControllerProvider);
    await c.read(conversationListProvider.notifier).retry();
    c.read(activeConversationIdProvider.notifier).state = 'cnv_lin';
    await _settle();
    expect(_texts(c), ['在吗']);

    fake0.go(oh.ConnectionState.reconnecting);
    fake0.direct['cnv_lin']!.add(oh.HistoryMessage(
      id: 'msg_b',
      conversationId: 'cnv_lin',
      senderId: 'agt_lin',
      senderType: 'agent',
      text: '断线时发的',
      createdAt: DateTime.utc(2026, 12, 9, 4, 1),
    ));
    fake0.go(oh.ConnectionState.connected);
    await _settle();
    expect(_texts(c), ['断线时发的', '在吗']);
  });

  test('a reconnect fetches the conversation list again', () async {
    final (fake, c) = await _open('room_1');
    final before = fake.listFetches;
    fake.go(oh.ConnectionState.reconnecting);
    fake.extraConversations = [
      oh.HistoryConversation(
        id: 'cnv_new',
        agentId: 'agt_wb',
        agentName: 'WorkBuddy',
        lastMessageAt: DateTime.now(),
      ),
    ];
    fake.go(oh.ConnectionState.connected);
    await _settle();
    expect(fake.listFetches, greaterThan(before));
    expect(
      c.read(conversationListProvider).entries.map((e) => e.id),
      contains('cnv_new'),
    );
  });

  test('a message in a conversation the list does not know adds it, unread, '
      'and fetches the list for its real details', () async {
    final (fake, c) = await _open('room_1');
    final before = fake.listFetches;
    fake.extraConversations = [
      oh.HistoryConversation(
        id: 'cnv_01a2590b83f17380a2c63bc24eb07769',
        agentId: 'agt_wb',
        agentName: 'WorkBuddy',
        lastMessageAt: DateTime.now(),
      ),
    ];
    fake.push(const oh.HistoryMessage(
      id: 'msg_new',
      conversationId: 'cnv_01a2590b83f17380a2c63bc24eb07769',
      senderId: 'agt_wb',
      senderType: 'agent',
      senderName: 'WorkBuddy',
      text: '测试',
    ));
    await _settle();
    var row = c
        .read(conversationListProvider)
        .entries
        .firstWhere((e) => e.id == 'cnv_01a2590b83f17380a2c63bc24eb07769');
    expect(row.unread, 1);
    expect(row.waiting, isTrue);
    expect(row.lastMessage, '测试');

    await Future<void>.delayed(const Duration(milliseconds: 400));
    await _settle();
    expect(fake.listFetches, before + 1);
    row = c
        .read(conversationListProvider)
        .entries
        .firstWhere((e) => e.id == 'cnv_01a2590b83f17380a2c63bc24eb07769');
    expect(row.unread, 1, reason: 'the refetch keeps the unread mark');
    expect(row.agentName, 'WorkBuddy');
    // Newest first: the new chat is at the top of the 1:1 rows.
    expect(
      c
          .read(conversationListProvider)
          .entries
          .where((e) => !e.isGroup)
          .first
          .id,
      'cnv_01a2590b83f17380a2c63bc24eb07769',
    );
  });
}

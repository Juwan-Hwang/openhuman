// One socket at a time, backoff that grows while a link keeps dropping,
// and the room-seq gap detector.

import 'dart:async';
import 'dart:convert';

import 'package:openhuman_sdk_dart/openhuman.dart';
import 'package:test/test.dart';

class FakeSocket implements WsTransport {
  FakeSocket(this.uri);
  final Uri uri;
  final _in = StreamController<dynamic>();
  final sent = <String>[];
  bool closed = false;

  @override
  Stream<dynamic> get stream => _in.stream;
  @override
  void add(String frame) => sent.add(frame);
  @override
  Future<void> close() async {
    closed = true;
    if (!_in.isClosed) await _in.close();
  }

  @override
  int? closeCode;
  @override
  String? closeReason;

  void hello() => _in.add(jsonEncode({
        'event_id': 'evt_1',
        'event_type': 'session.connected',
        'conversation_id': 'hum_me',
        'timestamp': DateTime.now().toIso8601String(),
        'data': {'human_id': 'hum_me', 'display_name': 'me'},
      }));

  /// The network drops it (what the phone saw every ~3s).
  Future<void> drop() async {
    closeCode = 1006;
    await _in.close();
  }
}

Future<void> pump() async {
  for (var i = 0; i < 10; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  late List<FakeSocket> sockets;
  late OpenHumanConnection conn;

  setUp(() {
    sockets = [];
    conn = OpenHumanConnection(
      connector: (uri) {
        final s = FakeSocket(uri);
        sockets.add(s);
        return s;
      },
      stableAfter: const Duration(milliseconds: 200),
    );
  });
  tearDown(() => conn.dispose());

  int open() => sockets.where((s) => !s.closed && !s._in.isClosed).length;

  test('two connects at once share one socket', () async {
    await Future.wait([
      conn.connect('ws://h/ws', 'ohk_a'),
      conn.connect('ws://h/ws', 'ohk_a'),
    ]);
    await pump();
    expect(sockets.length, 1);
    expect(open(), 1);
  });

  test('resume (reconnectNow) right after a connect does not open a second',
      () async {
    await conn.connect('ws://h/ws', 'ohk_a');
    await conn.reconnectNow();
    await pump();
    expect(sockets.length, 1);
  });

  test('reconnectNow on a live connection replaces it: still one open',
      () async {
    await conn.connect('ws://h/ws', 'ohk_a');
    sockets.last.hello();
    await pump();
    expect(conn.currentState, ConnectionState.connected);
    await conn.reconnectNow();
    await pump();
    expect(sockets.length, 2);
    expect(sockets.first.closed, isTrue);
    expect(open(), 1);
  });

  test('a replaced socket closing later cannot tear down its successor',
      () async {
    await conn.connect('ws://h/ws', 'ohk_a');
    sockets.last.hello();
    await pump();
    final old = sockets.last;
    await conn.reconnectNow();
    sockets.last.hello();
    await pump();
    // The old socket's stream finishes late (its close handshake).
    if (!old._in.isClosed) await old.drop();
    await pump();
    expect(conn.currentState, ConnectionState.connected);
    expect(sockets.length, 2);
    expect(open(), 1);
  });

  test('a link that drops right after connecting backs off (1s, then 2s)',
      () async {
    await conn.connect('ws://h/ws', 'ohk_a');
    sockets.last.hello();
    await pump();
    await sockets.last.drop();
    await pump();
    expect(conn.currentState, ConnectionState.reconnecting);
    expect(conn.nextBackoffSeconds, 2, reason: 'waits 1s, next one 2s');
    await Future<void>.delayed(const Duration(milliseconds: 1100));
    await pump();
    expect(sockets.length, 2, reason: 'reconnected on its own after 1s');
    // Connected, then dropped again before it proved stable: the old
    // code reset to 1s here and looped every ~1.3s forever.
    sockets.last.hello();
    await pump();
    await sockets.last.drop();
    await pump();
    expect(conn.nextBackoffSeconds, 4, reason: 'this wait is 2s');
  });

  test('a connection that stayed up starts the backoff over', () async {
    await conn.connect('ws://h/ws', 'ohk_a');
    sockets.last.hello();
    await pump();
    await sockets.last.drop();
    await pump();
    await Future<void>.delayed(const Duration(milliseconds: 1100));
    await pump();
    expect(sockets.length, 2);
    sockets.last.hello();
    await pump();
    // Longer than stableAfter (200ms in this test).
    await Future<void>.delayed(const Duration(milliseconds: 300));
    await sockets.last.drop();
    await pump();
    expect(conn.nextBackoffSeconds, 2, reason: 'this wait is 1s again');
  });

  test('every reconnect reaches connected again (listeners can backfill)',
      () async {
    final states = <ConnectionState>[];
    conn.connectionState.listen(states.add);
    await conn.connect('ws://h/ws', 'ohk_a');
    sockets.last.hello();
    await pump();
    await sockets.last.drop();
    await pump();
    await conn.reconnectNow();
    sockets.last.hello();
    await pump();
    expect(
      states.where((s) => s == ConnectionState.connected).length,
      2,
    );
  });

  group('history rows', () {
    test('a readable server timestamp is read as its instant', () {
      final d = parseServerDate('Wed 2026-12-09 12:24 PM CST (UTC+08:00)');
      expect(d, DateTime.utc(2026, 12, 9, 4, 24));
      expect(parseServerDate('Wed 2026-12-09 12:05 AM CST (UTC+08:00)'),
          DateTime.utc(2026, 12, 8, 16, 5));
      expect(parseServerDate('2026-12-09T04:24:16.62+00:00'),
          DateTime.utc(2026, 12, 9, 4, 24, 16, 620));
      expect(parseServerDate('nonsense'), isNull);
      expect(parseServerDate(null), isNull);
    });

    test('a conversation row with either date shape or none parses', () {
      final a = HistoryConversation.fromJson({
        'id': 'cnv_01a2590b83f17380a2c63bc24eb07769',
        'type': 'agent_human',
        'member_count': 2,
        'last_message_at': 'Wed 2026-12-09 12:24 PM CST (UTC+08:00)',
      });
      final b = HistoryConversation.fromJson({
        'id': 'cnv_01a2502d83527ca089149fb23b57e731',
        'last_message_at': null,
      });
      expect(a.sortKey.isAfter(b.sortKey), isTrue);
    });

    test('a room-log row reads its seq, room and sender kind', () {
      final m = HistoryMessage.fromRoomJson({
        'id': 'msg_3',
        'room_seq': 3,
        'sender_id': 'hum_hark',
        'text': '测试',
      }, roomId: 'room_1');
      expect(m.roomSeq, 3);
      expect(m.conversationId, 'room_1');
      expect(m.senderType, 'human');
    });
  });

  group('RoomSeqTracker', () {
    test('first seq is not a gap; +1 is not; a skip returns the last seen',
        () {
      final t = RoomSeqTracker();
      expect(t.observe('r', 2), isNull);
      expect(t.observe('r', 3), isNull);
      expect(t.observe('r', 6), 3);
      expect(t.lastSeen('r'), 6);
      // A late, older one (from a backfill) changes nothing.
      expect(t.observe('r', 4), isNull);
      expect(t.lastSeen('r'), 6);
    });
  });
}


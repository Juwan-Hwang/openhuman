// One headcount for a room: members plus people who joined from their own
// tool (everyone is a person), the same in the
// header, the details pane and the row, and live as people come and go.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openhuman_client/app/theme.dart';
import 'package:openhuman_client/core/sdk_provider.dart';
import 'package:openhuman_client/features/chat/details_panel.dart';
import 'package:openhuman_sdk_dart/openhuman.dart' as oh;

import 'visual/harness.dart';

class _Room extends FakeClient {
  final members = <Map<String, dynamic>>[
    {'human_id': 'hum_me', 'display_name': '黄治文', 'role': 'owner'},
    {'human_id': 'hum_lin', 'display_name': '林晓', 'role': 'member'},
  ];

  @override
  Future<Map<String, dynamic>> getRoom(String roomId) async => {
        'id': roomId,
        'title': '发布评审',
        'members': List.of(members),
      };

  @override
  Future<List<Map<String, dynamic>>> listRoomCallers(String roomId) async => [
        {
          'target': 'key_1:333a',
          'key_id': 'key_1',
          'session': '333a',
          'display_name': '1 · 333a',
          'tools': ['read_file', 'run'],
          'live': false,
        },
        // A second window of the same AI counts once.
        {
          'target': 'key_1:9b0c',
          'key_id': 'key_1',
          'session': '9b0c',
          'display_name': '1 · 9b0c',
          'tools': ['read_file'],
          'live': true,
        },
      ];
}

void main() {
  test('label: everyone is counted as a person', () {
    expect(const RoomHeadcount(people: 2, callers: 1).label, '3 人');
    expect(const RoomHeadcount(people: 3).label, '3 人');
    expect(const RoomHeadcount().label, isNull);
  });

  test('tool joiners are counted by key, not by window', () {
    final callers = roomCallerPeople([
      {'key_id': 'k1', 'session': 'aa', 'display_name': 'WB · aa', 'live': false},
      {'key_id': 'k1', 'session': 'bb', 'display_name': 'WB · bb', 'live': true},
      {'key_id': 'k2', 'session': 'cc', 'display_name': 'Codex · cc'},
    ]);
    expect(callers.length, 2);
    expect(callers.first.name, 'WB');
    expect(callers.first.sessions, 2);
    expect(callers.first.live, isTrue);
  });

  testWidgets('details pane counts tool joiners and follows a removal live',
      (tester) async {
    tester.view.physicalSize = const Size(400, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final fake = _Room();
    final c = ProviderContainer(overrides: [
      openHumanClientProvider.overrideWithValue(fake),
      currentHumanProvider.overrideWith(
        (ref) => const oh.HumanSession(id: 'hum_me', displayName: '黄治文'),
      ),
      connectionStateProvider
          .overrideWith((ref) => Stream.value(oh.ConnectionState.connected)),
    ]);
    addTearDown(c.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: c,
      child: MaterialApp(
        theme: darkTheme,
        home: const Scaffold(
          body: Align(
            alignment: Alignment.centerRight,
            child: DetailsPanel(),
          ),
        ),
      ),
    ));
    await c.read(conversationListProvider.notifier).retry();
    c.read(activeConversationIdProvider.notifier).state = 'room_1';
    await tester.pumpAndSettle();

    expect(find.text('3 人 · 群主'), findsOneWidget);
    // The tool joiner is listed with the people, tagged 工具接入.
    expect(find.byKey(const ValueKey('member-caller-key_1')), findsOneWidget);
    expect(find.text('工具接入'), findsOneWidget);
    // Nobody here is an AI: no console word calls anyone that.
    expect(find.textContaining(RegExp(r'(^|[^A-Za-z])AI([^A-Za-z]|$)')),
        findsNothing);
    // The row agrees with the pane (the history said 4).
    String? rowCount() => c
        .read(conversationListProvider)
        .entries
        .firstWhere((e) => e.id == 'room_1')
        .memberCount
        ?.toString();
    expect(rowCount(), '2');

    // The owner removes 林晓 elsewhere: the server says so on the socket.
    fake.members.removeWhere((m) => m['human_id'] == 'hum_lin');
    fake.raw.add(oh.OpenHumanEvent(
      eventId: 'evt_1',
      eventType: 'room.member_left',
      conversationId: 'room_1',
      timestamp: DateTime.now(),
      data: const {
        'participant_id': 'hum_lin',
        'display_name': '林晓',
        'reason': 'kicked',
      },
    ));
    await tester.pumpAndSettle();
    expect(find.text('2 人 · 群主'), findsOneWidget);
    expect(rowCount(), '1');
    expect(c.read(roomHeadcountProvider('room_1')).label, '2 人');
  });
}

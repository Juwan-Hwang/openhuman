// One headcount for a room: members plus people who joined from their own
// tool (everyone is a person), the same in the
// header, the details pane and the row, and live as people come and go.

import 'package:flutter/material.dart';
import 'package:flutter_chat_types/flutter_chat_types.dart' as types;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openhuman_client/app/theme.dart';
import 'package:openhuman_client/core/identity.dart';
import 'package:openhuman_client/core/sdk_provider.dart';
import 'package:openhuman_client/features/chat/conversation_sidebar.dart';
import 'package:openhuman_client/features/chat/details_panel.dart';
import 'package:openhuman_client/features/chat/stream/message_stream.dart';
import 'package:openhuman_client/widgets/avatar.dart';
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

  /// Joiners still in the room; the owner can remove them.
  bool joinerGone = false;
  final removedCallers = <String>[];

  @override
  Future<bool> removeRoomCaller(String roomId, String keyId) async {
    removedCallers.add(keyId);
    joinerGone = true;
    return true;
  }

  @override
  Future<List<Map<String, dynamic>>> listRoomCallers(String roomId) async =>
      joinerGone ? const [] : [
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


  test('a tool joiner is named by their key, not 未命名联系人', () {
    final bare = Caller.parse('Workbuddy · a3f9');
    expect(bare.anonymous, isTrue);
    final named = bare.inRoom();
    expect(named.name, 'Workbuddy');
    // The tool is the name already: no "通过 WorkBuddy" after it.
    expect(named.via, isNull);
    expect(named.tag, 'a3f9');
    // The joiner list wins when it knows the tag.
    expect(
      Caller.parse('agt_0193').inRoom(byTag: const {}).anonymous,
      isTrue,
    );
    expect(
      Caller.parse('Workbuddy · a3f9').inRoom(byTag: {'a3f9': '小周'}).name,
      '小周',
    );
    // Someone with a person in their name keeps it.
    expect(Caller.parse('小明的 Claude Code · a3f9').inRoom().name, '小明');
    expect(
      roomCallerPeople([
        {'key_id': 'key_1', 'session': 'a3f9', 'display_name': 'WB · a3f9'},
      ]).single.tags,
      ['a3f9'],
    );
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

  Future<(_Room, ProviderContainer)> pumpPane(
    WidgetTester tester, {
    Widget? child,
  }) async {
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
        home: Scaffold(
          body: child ??
              const Align(
                alignment: Alignment.centerRight,
                child: DetailsPanel(),
              ),
        ),
      ),
    ));
    await c.read(conversationListProvider.notifier).retry();
    c.read(activeConversationIdProvider.notifier).state = 'room_1';
    await tester.pumpAndSettle();
    return (fake, c);
  }

  testWidgets('the owner removes a tool joiner like any member',
      (tester) async {
    final (fake, c) = await pumpPane(tester);
    final row = find.byKey(const ValueKey('member-caller-key_1'));
    final x = find.byKey(const ValueKey('member-remove-key_1'));
    expect(x, findsOneWidget);
    // Flush at the row's right edge, like a member's.
    final rowBox = tester.getRect(row);
    expect(rowBox.right - tester.getRect(x).right, lessThan(16));
    final memberX = find.byKey(const ValueKey('member-remove-hum_lin'));
    expect(tester.getRect(memberX).right, tester.getRect(x).right);

    await tester.tap(x);
    await tester.pumpAndSettle();
    expect(find.text('要移除“1”吗？'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, '移除'));
    await tester.pumpAndSettle();
    expect(fake.removedCallers, ['key_1']);
    expect(row, findsNothing);
    expect(find.text('2 人 · 群主'), findsOneWidget);
  });

  testWidgets('a tool joiner leaving does not take a member off the count',
      (tester) async {
    final (fake, c) = await pumpPane(tester);
    int? rowCount() => c
        .read(conversationListProvider)
        .entries
        .firstWhere((e) => e.id == 'room_1')
        .memberCount;
    expect(rowCount(), 2);
    fake.joinerGone = true;
    fake.raw.add(oh.OpenHumanEvent(
      eventId: 'evt_2',
      eventType: 'room.member_left',
      conversationId: 'room_1',
      timestamp: DateTime.now(),
      data: const {
        'participant_id': 'key_1',
        'display_name': '1',
        'reason': 'kicked',
      },
    ));
    await tester.pumpAndSettle();
    expect(rowCount(), 2);
    expect(c.read(roomHeadcountProvider('room_1')).label, '2 人');
    expect(find.text('2 人 · 群主'), findsOneWidget);
  });

  testWidgets('the sidebar row shows the same count and faces as the header',
      (tester) async {
    final (_, c) = await pumpPane(
      tester,
      child: const SizedBox(width: 320, child: ConversationSidebar()),
    );
    expect(find.byKey(const ValueKey('room-count-room_1')), findsOneWidget);
    expect(find.text('3 人'), findsOneWidget);
    expect(c.read(roomFaceNamesProvider('room_1')), ['黄治文', '林晓', '1']);
    final face = tester.widget<RoomAvatar>(find.byType(RoomAvatar).first);
    expect(face.members, ['黄治文', '林晓', '1']);
  });

  testWidgets('a message from a tool joiner carries their name',
      (tester) async {
    final msg = types.TextMessage(
      id: 'm1',
      author: const types.User(id: 'agt_wb', firstName: 'Workbuddy · a3f9'),
      createdAt: DateTime(2026, 12, 8, 12).millisecondsSinceEpoch,
      text: '我看完了',
    );
    Future<void> pump({required bool room}) => tester.pumpWidget(MaterialApp(
          theme: darkTheme,
          home: Scaffold(
            body: MessageStream(
              messages: [msg],
              meId: 'hum_me',
              room: room,
              joinerNames: const {'a3f9': 'Workbuddy'},
            ),
          ),
        ));
    await pump(room: true);
    expect(find.text('Workbuddy'), findsOneWidget);
    expect(find.text(Caller.unnamed), findsNothing);
    expect(find.text('通过 WorkBuddy'), findsNothing);
  });
}

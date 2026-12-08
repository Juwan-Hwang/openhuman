// Rooms in the trash. The reported bug: three trashed groups showed as
// "未命名联系人" with a person's face, and the red delete did nothing.
// The trash dropped a row's kind and title, and permanent delete went
// down the conversation route, which cannot remove a room.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openhuman_sdk_dart/openhuman.dart' as oh;

import 'package:openhuman_client/core/identity.dart';
import 'package:openhuman_client/core/sdk_provider.dart';
import 'package:openhuman_client/features/chat/conversation_sidebar.dart';
import 'package:openhuman_client/widgets/avatar.dart';

class _Server extends oh.OpenHumanClient {
  /// Trashed rooms: id → my role in it.
  final rooms = <String, String>{};
  final people = <String>{};
  final left = <String>[];
  final restored = <String>[];
  final destroyed = <String>[];
  bool down = false;

  @override
  Future<List<oh.HistoryConversation>> fetchTrash({int limit = 50}) async => [
        for (final id in rooms.keys)
          oh.HistoryConversation(
            id: id,
            type: 'group',
            title: 'work',
            memberCount: 3,
          ),
        for (final id in people)
          oh.HistoryConversation(
            id: id,
            type: 'agent_human',
            agentId: 'agt_$id',
            agentName: '林晓 via Cursor',
          ),
      ];

  @override
  Future<List<oh.HistoryConversation>> fetchConversations({
    int limit = 50,
  }) async =>
      const [];

  @override
  Future<Map<String, dynamic>> getRoom(String roomId) async {
    if (down) throw Exception('timeout');
    return {
      'id': roomId,
      'name': 'work',
      'members': [
        {'participant_id': 'hum_me', 'display_name': '我', 'role': rooms[roomId]},
        {'participant_id': 'hum_x', 'display_name': '小王', 'role': 'member'},
      ],
    };
  }

  @override
  Future<bool> leaveRoom(String roomId) async {
    if (down) return false;
    left.add(roomId);
    rooms.remove(roomId);
    return true;
  }

  @override
  Future<bool> restoreConversation(String conversationId) async {
    restored.add(conversationId);
    return true;
  }

  @override
  Future<bool> deleteConversationPermanently(String conversationId) async {
    // The conversation route refuses a room, as the server does once the
    // room ever had a caller key.
    if (conversationId.startsWith('room_') || down) return false;
    people.remove(conversationId);
    destroyed.add(conversationId);
    return true;
  }
}

Future<void> _openTrash(WidgetTester tester, _Server server) async {
  await tester.pumpWidget(ProviderScope(
    overrides: [
      openHumanClientProvider.overrideWithValue(server),
      currentHumanProvider.overrideWith(
        (_) => const oh.HumanSession(id: 'hum_me', displayName: '我'),
      ),
    ],
    child: const MaterialApp(home: Scaffold(body: ConversationSidebar())),
  ));
  await tester.tap(find.byKey(const ValueKey('open-trash')));
  await tester.pumpAndSettle();
}

Finder _inRow(String id, Finder f) => find.descendant(
      of: find.byKey(ValueKey('trash-row-$id')),
      matching: f,
    );

void main() {
  testWidgets('a trashed room shows its name and group face', (tester) async {
    final server = _Server()
      ..rooms['room_a'] = 'owner'
      ..people.add('conv_b');
    await _openTrash(tester, server);

    expect(_inRow('room_a', find.text('work')), findsOneWidget);
    expect(_inRow('room_a', find.byType(RoomAvatar)), findsOneWidget);
    expect(_inRow('room_a', find.byType(PersonAvatar)), findsNothing);
    expect(find.text(Caller.unnamed), findsNothing);

    // A person keeps the name the sidebar gives them.
    expect(_inRow('conv_b', find.text('林晓')), findsOneWidget);
    expect(_inRow('conv_b', find.byType(PersonAvatar)), findsOneWidget);
  });

  testWidgets('owner deleting a trashed room dissolves it after a confirm',
      (tester) async {
    final server = _Server()..rooms['room_a'] = 'owner';
    await _openTrash(tester, server);

    await tester.tap(find.byKey(const ValueKey('trash-destroy-room_a')));
    await tester.pumpAndSettle();
    expect(find.text('解散群聊？'), findsOneWidget);
    expect(find.textContaining('所有成员都会失去这个群和聊天记录'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('trash-destroy-confirm')));
    await tester.pumpAndSettle();

    expect(server.left, ['room_a']);
    expect(server.restored, isEmpty);
    expect(find.byKey(const ValueKey('trash-row-room_a')), findsNothing);
    expect(find.text('群聊已解散'), findsOneWidget);
  });

  testWidgets('member deleting a trashed room leaves it', (tester) async {
    final server = _Server()..rooms['room_a'] = 'member';
    await _openTrash(tester, server);

    await tester.tap(find.byKey(const ValueKey('trash-destroy-room_a')));
    await tester.pumpAndSettle();
    expect(find.text('退出群聊？'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('trash-destroy-confirm')));
    await tester.pumpAndSettle();

    // Put back for the others first, then out for me.
    expect(server.restored, ['room_a']);
    expect(server.left, ['room_a']);
    expect(find.byKey(const ValueKey('trash-row-room_a')), findsNothing);
    expect(find.text('已退出群聊'), findsOneWidget);
  });

  testWidgets('a failed delete says so and keeps the row', (tester) async {
    final server = _Server()
      ..rooms['room_a'] = 'owner'
      ..people.add('conv_b');
    await _openTrash(tester, server);
    server.down = true;

    await tester.tap(find.byKey(const ValueKey('trash-destroy-room_a')));
    await tester.pumpAndSettle();
    expect(find.textContaining('无法删除群聊'), findsOneWidget);
    expect(find.byKey(const ValueKey('trash-row-room_a')), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('trash-destroy-conv_b')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('trash-destroy-confirm')));
    await tester.pumpAndSettle();
    expect(find.text('无法删除，请稍后再试'), findsOneWidget);
    expect(find.byKey(const ValueKey('trash-row-conv_b')), findsOneWidget);
  });

  testWidgets('emptying the trash removes rooms too', (tester) async {
    final server = _Server()
      ..rooms['room_a'] = 'owner'
      ..rooms['room_c'] = 'member'
      ..people.add('conv_b');
    await _openTrash(tester, server);

    await tester.tap(find.byKey(const ValueKey('trash-empty')));
    await tester.pumpAndSettle();
    expect(find.textContaining('其中 2 个群聊'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('trash-empty-confirm')));
    await tester.pumpAndSettle();

    expect(server.left.toSet(), {'room_a', 'room_c'});
    expect(server.destroyed, ['conv_b']);
    expect(find.text('废纸篓为空'), findsOneWidget);
  });

  testWidgets('a restored room comes back to the list as a group',
      (tester) async {
    final server = _Server()..rooms['room_a'] = 'owner';
    await _openTrash(tester, server);
    await tester.tap(find.byKey(const ValueKey('trash-restore-room_a')));
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ConversationSidebar)),
    );
    final back = container
        .read(conversationListProvider)
        .entries
        .firstWhere((c) => c.id == 'room_a');
    expect(back.isGroup, isTrue);
    expect(back.displayName, 'work');
  });
}

// Removed from a room: what I send there reads as not sent, the room
// closes for me, and my seat leaves the count.

import 'package:flutter/material.dart';
import 'package:flutter_chat_types/flutter_chat_types.dart' as types;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openhuman_client/core/sdk_provider.dart';
import 'package:openhuman_client/features/chat/chat_controller.dart';
import 'package:openhuman_client/features/chat/message_adapter.dart';
import 'package:openhuman_client/features/chat/room_composer.dart';
import 'package:openhuman_sdk_dart/openhuman.dart' as oh;

import 'visual/harness.dart';

Future<void> _settle() async {
  for (var i = 0; i < 5; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

oh.OpenHumanEvent _event(String type, String conv, Map<String, dynamic> data) =>
    oh.OpenHumanEvent(
      eventId: 'evt_${DateTime.now().microsecondsSinceEpoch}',
      eventType: type,
      conversationId: conv,
      timestamp: DateTime.now(),
      data: data,
    );

Future<(FakeClient, ProviderContainer)> _open(String conv) async {
  final fake = FakeClient();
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

types.Message _newestMine(ProviderContainer c) => c
    .read(chatControllerProvider)
    .firstWhere((m) => m.author.id == 'hum_me');

void main() {
  test('not_a_member: the message failed, the room closes, the count drops',
      () async {
    final (fake, c) = await _open('room_1');
    final count = c
        .read(conversationListProvider)
        .entries
        .firstWhere((e) => e.id == 'room_1')
        .memberCount!;

    expect(c.read(chatControllerProvider.notifier).sendReply('还在吗'), isTrue);
    await _settle();
    expect(_newestMine(c).status, types.Status.sent);

    fake.raw.add(_event('error', 'room_1', {
      'code': 'not_a_member',
      'message': 'You are not a member of this room.',
    }));
    await _settle();

    final m = _newestMine(c);
    expect((m as types.TextMessage).text, '还在吗');
    expect(m.status, types.Status.error);
    expect(m.metadata?[kFailure], '未发送：你已不在此群聊中');
    expect(c.read(removedRoomsProvider), contains('room_1'));
    expect(
      c
          .read(conversationListProvider)
          .entries
          .firstWhere((e) => e.id == 'room_1')
          .memberCount,
      count - 1,
    );
    // Nothing more goes into a room that dropped me.
    expect(c.read(chatControllerProvider.notifier).sendReply('喂'), isFalse);
  });

  test('a late socket write does not turn a refusal back into 已发送',
      () async {
    final (fake, c) = await _open('room_1');
    c.read(chatControllerProvider.notifier).sendReply('抢在前面');
    // The refusal lands before the write's future resolves.
    fake.raw.add(_event('error', 'room_1', {'code': 'not_a_member'}));
    await _settle();
    expect(_newestMine(c).status, types.Status.error);
  });

  test('reply.delivered false: not sent in a room, still sent in a 1:1',
      () async {
    final (fake, c) = await _open('room_1');
    c.read(chatControllerProvider.notifier).sendReply('群里一句');
    await _settle();
    fake.raw.add(_event('reply.delivered', 'room_1', {'delivered': false}));
    await _settle();
    expect(_newestMine(c).status, types.Status.error);

    c.read(activeConversationIdProvider.notifier).state = 'cnv_lin';
    await _settle();
    c.read(chatControllerProvider.notifier).sendReply('单聊一句');
    await _settle();
    fake.raw.add(_event('reply.delivered', 'cnv_lin', {'delivered': false}));
    await _settle();
    expect(_newestMine(c).status, types.Status.sent);
    fake.raw.add(_event('reply.delivered', 'cnv_lin', {'delivered': true}));
    await _settle();
    expect(_newestMine(c).status, types.Status.delivered);
  });

  test('room.member_left naming me closes the room', () async {
    final (fake, c) = await _open('room_1');
    fake.raw.add(_event('room.member_left', 'room_1', {
      'participant_id': 'hum_me',
      'display_name': '黄治文',
      'reason': 'kicked',
    }));
    await _settle();
    expect(c.read(removedRoomsProvider), contains('room_1'));
  });

  testWidgets('a closed composer says why and offers no field',
      (tester) async {
    await tester.pumpWidget(ProviderScope(
      child: MaterialApp(
        home: Scaffold(
          body: Composer(
            enabled: true,
            onSend: (_) {},
            closed: '你已不在此群聊中，无法发送消息',
          ),
        ),
      ),
    ));
    expect(find.byKey(const ValueKey('composer-closed')), findsOneWidget);
    expect(find.text('你已不在此群聊中，无法发送消息'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
  });
}

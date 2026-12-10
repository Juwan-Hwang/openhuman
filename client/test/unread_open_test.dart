// BUG-05: the unread badge stayed on the conversation that was open and
// already answered. The first message with nothing open, and the first
// history load, open a conversation by setting activeConversationIdProvider
// directly, without markRead; and a reply never cleared the count.
// Seen while filming with Claude Code 2.1.306 (2026-12-09).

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

/// A server with nothing on it yet: Alice's client has just opened.
class _EmptyClient extends FakeClient {
  @override
  Future<List<oh.HistoryConversation>> fetchConversations({
    int limit = 50,
  }) async => const [];

  @override
  Future<List<oh.HistoryMessage>> fetchMessages(
    String conversationId, {
    int limit = 100,
  }) async => const [];
}

oh.MessageReceivedData _from(String conv, String id, String text) =>
    oh.MessageReceivedData(
      conversationId: conv,
      messageId: id,
      senderId: 'agt_leo',
      senderType: 'agent',
      senderName: 'Leo',
      text: text,
    );

Future<(_EmptyClient, ProviderContainer)> _start() async {
  final fake = _EmptyClient();
  final c = ProviderContainer(
    overrides: [
      openHumanClientProvider.overrideWithValue(fake),
      currentHumanProvider.overrideWith(
        (ref) => const oh.HumanSession(id: 'hum_me', displayName: 'Alice'),
      ),
    ],
  );
  addTearDown(c.dispose);
  // The list subscribes to messages before the chat controller, as in the
  // app (the sidebar is built first): the list sees the message while
  // nothing is open yet, then the controller opens it.
  c.read(conversationListProvider);
  c.read(chatControllerProvider);
  await c.read(conversationListProvider.notifier).retry();
  await _settle();
  return (fake, c);
}

int _unread(ProviderContainer c, String id) => c
    .read(conversationListProvider)
    .entries
    .firstWhere((e) => e.id == id)
    .unread;

void main() {
  test(
    'the first message, opened because nothing was open, is not unread',
    () async {
      final (fake, c) = await _start();
      expect(c.read(activeConversationIdProvider), isNull);
      fake.msgs.add(_from('cnv_leo', 'msg_1', 'Alice, got 10 minutes?'));
      await _settle();
      expect(c.read(activeConversationIdProvider), 'cnv_leo');
      expect(_unread(c, 'cnv_leo'), 0);
    },
  );

  test(
    'opening a conversation by setting it active clears its badge',
    () async {
      final (fake, c) = await _start();
      fake.msgs.add(_from('cnv_leo', 'msg_1', 'first'));
      await _settle();
      fake.msgs.add(_from('cnv_mia', 'msg_2', 'second'));
      await _settle();
      expect(_unread(c, 'cnv_mia'), 1, reason: 'not open: it counts');
      c.read(activeConversationIdProvider.notifier).state = 'cnv_mia';
      await _settle();
      expect(_unread(c, 'cnv_mia'), 0);
    },
  );

  test('replying clears the badge', () async {
    final (fake, c) = await _start();
    fake.msgs.add(_from('cnv_leo', 'msg_1', 'first'));
    await _settle();
    fake.msgs.add(_from('cnv_mia', 'msg_2', 'second'));
    await _settle();
    expect(_unread(c, 'cnv_mia'), 1);
    c.read(conversationListProvider.notifier).markAnswered('cnv_mia', 'ok');
    expect(_unread(c, 'cnv_mia'), 0);
  });

  test('an answer in the open conversation leaves no badge', () async {
    final (fake, c) = await _start();
    fake.msgs.add(_from('cnv_leo', 'msg_1', 'Alice, got 10 minutes?'));
    await _settle();
    expect(c.read(chatControllerProvider.notifier).sendReply('Yes'), isTrue);
    await _settle();
    fake.msgs.add(_from('cnv_leo', 'msg_3', 'thanks'));
    await _settle();
    expect(_unread(c, 'cnv_leo'), 0);
  });
}

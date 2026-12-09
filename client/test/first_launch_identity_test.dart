// First launch after install: the `session.connected` greeting arrives
// while the sign-in screen is up, before the chat controller exists to
// hear it, and nothing else published who I am except one /v1/me read.
// The reported bug: the owner of a brand-new group saw 退出群聊 and no
// 邀请 in the details pane, the self avatar read "我" and their own
// member row had no 我 tag, until a reconnect minutes later.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openhuman_client/app/theme.dart';
import 'package:openhuman_client/core/profile.dart';
import 'package:openhuman_client/core/sdk_provider.dart';
import 'package:openhuman_client/features/chat/chat_controller.dart';
import 'package:openhuman_client/features/chat/details_panel.dart';
import 'package:openhuman_sdk_dart/openhuman.dart' as oh;

import 'visual/harness.dart';

/// Connected before any screen looked; /v1/me does not answer.
class _FirstLaunch extends FakeClient {
  oh.HumanSession? session =
      const oh.HumanSession(id: 'hum_me', displayName: '黄治文');

  @override
  oh.HumanSession? get currentHuman => session;

  @override
  Future<oh.HumanProfile> getMe() async => throw Exception('timeout');
}

void main() {
  testWidgets('the owner gets owner controls with no greeting heard and '
      'no /v1/me', (tester) async {
    tester.view.physicalSize = const Size(400, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final fake = _FirstLaunch();
    // No currentHumanProvider override: the app's own wiring decides.
    final c = ProviderContainer(overrides: [
      openHumanClientProvider.overrideWithValue(fake),
      connectionStateProvider
          .overrideWith((ref) => Stream.value(oh.ConnectionState.connected)),
    ]);
    addTearDown(c.dispose);
    // What the chat screen starts.
    c.read(chatControllerProvider);
    c.read(myProfileProvider);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: c,
      child: MaterialApp(
        theme: darkTheme,
        home: const Scaffold(
          body: Align(alignment: Alignment.centerRight, child: DetailsPanel()),
        ),
      ),
    ));
    await c.read(conversationListProvider.notifier).retry();
    c.read(activeConversationIdProvider.notifier).state = 'room_1';
    await tester.pumpAndSettle();

    expect(c.read(currentHumanProvider)?.id, 'hum_me');
    expect(c.read(roomOwnershipProvider('room_1')), isTrue);
    expect(find.text('创建邀请码'), findsOneWidget);
    expect(find.text('退出群聊'), findsNothing);

    // Permanent delete from the trash decides by the same "me": dissolve.
    expect(
      await c.read(trashListProvider.notifier).trashedRoomRemoval(
            'room_1',
          ),
      TrashedRoomRemoval.dissolve,
    );

  });

  test('read while signed out, the identity still lands once the chat '
      'starts after connecting', () async {
    final fake = _FirstLaunch()..session = null;
    final c = ProviderContainer(overrides: [
      openHumanClientProvider.overrideWithValue(fake),
    ]);
    addTearDown(c.dispose);
    expect(c.read(currentHumanProvider), isNull);
    // Signed in on the sign-in screen: the SDK holds the session now.
    fake.session = const oh.HumanSession(id: 'hum_me', displayName: '黄治文');
    c.read(chatControllerProvider);
    await Future<void>.delayed(Duration.zero);
    expect(c.read(currentHumanProvider)?.id, 'hum_me');
    expect(c.read(myIdProvider), 'hum_me');
  });
}

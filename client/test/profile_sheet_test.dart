import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openhuman_client/app/theme.dart';
import 'package:openhuman_client/core/people.dart';
import 'package:openhuman_client/core/sdk_provider.dart';
import 'package:openhuman_client/features/chat/conversation_sidebar.dart';
import 'package:openhuman_sdk_dart/openhuman.dart' as oh;

import 'visual/harness.dart';

class _ProfileClient extends FakeClient {
  oh.HumanProfile me =
      const oh.HumanProfile(id: 'hum_me', displayName: '黄治文');
  final saved = <Map<String, String?>>[];
  bool refuse = false;

  @override
  Future<oh.HumanProfile> getMe() async => me;

  @override
  Future<oh.HumanProfile> updateMe({
    String? displayName,
    String? title,
    String? bio,
    String? avatarUrl,
    bool clearAvatar = false,
  }) async {
    if (refuse) {
      throw Exception(
        'PATCH /v1/me failed with 400: {"error":{"message":"display_name is at most 40 characters."}}',
      );
    }
    saved.add({'display_name': displayName, 'title': title});
    me = oh.HumanProfile(
      id: me.id,
      displayName: displayName ?? me.displayName,
      title: title,
    );
    return me;
  }
}

Future<(_ProfileClient, ProviderContainer)> _pump(WidgetTester tester) async {
  tester.view.physicalSize = const Size(900, 1000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  addTearDown(People.instance.clear);
  final fake = _ProfileClient();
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
          alignment: Alignment.centerLeft,
          child: ConversationSidebar(),
        ),
      ),
    ),
  ));
  await tester.pumpAndSettle();
  return (fake, c);
}

void main() {
  testWidgets('my avatar at the foot opens 个人资料, and a saved name shows '
      'everywhere at once', (tester) async {
    final (fake, c) = await _pump(tester);
    await tester.tap(find.byKey(const ValueKey('open-profile')));
    await tester.pumpAndSettle();
    expect(find.text('个人资料'), findsOneWidget);
    expect(find.text('更换头像'), findsOneWidget);

    final name = find.byKey(const ValueKey('profile-name'));
    expect(tester.widget<TextField>(name).controller!.text, '黄治文');
    await tester.enterText(name, '  治文  ');
    await tester.enterText(find.byKey(const ValueKey('profile-title')), '设计');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('profile-save')));
    await tester.pumpAndSettle();

    expect(fake.saved.single, {'display_name': '治文', 'title': '设计'});
    expect(c.read(currentHumanProvider)!.displayName, '治文');
    expect(People.instance.me!.name, '治文');
    expect(find.text('个人资料'), findsNothing, reason: 'closes after saving');
  });

  testWidgets('a refused save says why and keeps the sheet open',
      (tester) async {
    final (fake, _) = await _pump(tester);
    fake.refuse = true;
    await tester.tap(find.byKey(const ValueKey('open-profile')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('profile-name')), '新名字');
    await tester.pump(); // enterText does not draw a frame by itself
    await tester.tap(find.byKey(const ValueKey('profile-save')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('profile-error')), findsOneWidget);
    expect(find.textContaining('at most 40 characters'), findsOneWidget);
    expect(find.text('个人资料'), findsOneWidget);
  });

  testWidgets('an empty name cannot be saved', (tester) async {
    await _pump(tester);
    await tester.tap(find.byKey(const ValueKey('open-profile')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('profile-name')), '   ');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('profile-save')));
    await tester.pumpAndSettle();
    expect(find.text('个人资料'), findsOneWidget);
  });
}

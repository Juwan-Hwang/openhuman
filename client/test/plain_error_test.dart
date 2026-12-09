// No raw exception text on screen: the group settings sheet once read
// "无法加载：TimeoutException after 0:00:30.000000: Future not completed".

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openhuman_client/app/theme.dart';
import 'package:openhuman_client/core/plain_error.dart';
import 'package:openhuman_client/core/sdk_provider.dart';
import 'package:openhuman_client/features/chat/room_panel.dart';
import 'package:openhuman_sdk_dart/openhuman.dart' as oh;

import 'visual/harness.dart';

class _Stalled extends FakeClient {
  int calls = 0;
  @override
  Future<Map<String, dynamic>> getRoom(String roomId) async {
    calls++;
    if (calls == 1) {
      throw TimeoutException('Future not completed',
          const Duration(seconds: 30));
    }
    return super.getRoom(roomId);
  }
}

void main() {
  test('plain words for what went wrong', () {
    expect(
      plainError(TimeoutException('Future not completed',
          const Duration(seconds: 30))),
      kSlowNetwork,
    );
    expect(plainError(Exception('SocketException: Connection refused')),
        kNoNetwork);
    expect(
      plainError(Exception('PATCH /v1/me failed with 400: '
          '{"error":{"message":"名称最多 40 个字"}}')),
      '名称最多 40 个字',
    );
    expect(plainError(StateError('操作未完成')), '操作未完成');
    expect(plainError(Exception('GET /v1/rooms/x failed with 500: oops')),
        kSomethingWrong);
    expect(plainError(const FormatException('Unexpected character')),
        kSomethingWrong);
  });

  testWidgets('the group settings sheet: a stall reads plainly, 重试 loads',
      (tester) async {
    tester.view.physicalSize = const Size(900, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final fake = _Stalled();
    final c = ProviderContainer(overrides: [
      openHumanClientProvider.overrideWithValue(fake),
      currentHumanProvider.overrideWith(
        (ref) => const oh.HumanSession(id: 'hum_me', displayName: '黄治文'),
      ),
    ]);
    addTearDown(c.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: c,
      child: MaterialApp(
        theme: darkTheme,
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => RoomPanel.show(context, 'room_1'),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ));
    await c.read(conversationListProvider.notifier).retry();
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.text(kSlowNetwork), findsOneWidget);
    expect(find.textContaining('TimeoutException'), findsNothing);
    expect(find.textContaining('Future not completed'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('room-panel-retry')));
    await tester.pumpAndSettle();
    expect(find.text(kSlowNetwork), findsNothing);
    expect(find.text('邀请'), findsOneWidget);
    // roomInfoProvider's own 3s background retry.
    await tester.pump(const Duration(seconds: 5));
  });
}

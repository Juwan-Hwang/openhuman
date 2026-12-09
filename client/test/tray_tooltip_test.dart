import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openhuman_client/core/tray_service.dart';

// BUG-01. tray_manager 0.5.x: its Linux plugin has no setToolTip, and the
// unguarded call threw MissingPluginException out of main() before runApp,
// leaving Linux users with a blank window.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('tray_manager');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('tray hover text is only set where tray_manager implements it', () {
    expect(trayToolTipSupported(TargetPlatform.windows), isTrue);
    expect(trayToolTipSupported(TargetPlatform.macOS), isTrue);
    expect(trayToolTipSupported(TargetPlatform.linux), isFalse);
  });

  test('on Linux the plugin is never asked for a tooltip', () async {
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      // What the real Linux plugin answers: no such method.
      throw MissingPluginException();
    });
    await setTrayToolTip('OpenHuman', platform: TargetPlatform.linux);
    expect(calls, isEmpty);
  });

  test('a plugin without setToolTip does not throw', () async {
    // No handler registered: the channel answers MissingPluginException,
    // exactly what tray_manager's Linux plugin does.
    await expectLater(
      setTrayToolTip('OpenHuman · 2 条待回复', platform: TargetPlatform.windows),
      completes,
    );
  });

  test('where it is implemented, the text reaches the plugin', () async {
    final seen = <Object?>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'setToolTip') seen.add(call.arguments);
      return null;
    });
    await setTrayToolTip('OpenHuman', platform: TargetPlatform.macOS);
    expect(seen, hasLength(1));
    expect(seen.single.toString(), contains('OpenHuman'));
  });
}

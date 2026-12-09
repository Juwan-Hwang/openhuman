/// OpenHuman Client — Human Endpoint Runtime
///
/// Entry point for the Flutter application. Wraps the app in a
/// [ProviderScope] (Riverpod) and launches [OpenHumanApp].
library;

import 'dart:ui';

import 'package:flutter/material.dart';

import 'app/app.dart';

import 'core/notification_service.dart';
import 'core/session.dart';
import 'core/platform/files_platform.dart';
import 'core/tray_service.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  registerVideoBackends();
  await NotificationService.initialize();
  // The tray is a convenience: whatever a platform plugin throws while it
  // is set up, the console itself must still start.
  try {
    await TrayService.instance.initialize();
  } catch (e) {
    debugPrint('[OpenHuman] tray unavailable: $e');
  }

  // Without this, a single unhandled error — a send over a socket that
  // was reaped upstream, say — takes the whole application down rather
  // than failing the action that caused it. Report and carry on.
  FlutterError.onError = (details) {
    FlutterError.presentError(details);
    debugPrint('[OpenHuman] uncaught: ${details.exception}');
  };
  PlatformDispatcher.instance.onError = (error, stack) {
    debugPrint('[OpenHuman] uncaught: $error');
    return true;
  };

  runApp(
    const SessionRoot(
      child: OpenHumanApp(),
    ),
  );
}

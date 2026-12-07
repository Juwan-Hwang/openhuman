/// Signing out: forget the saved key and start the app over at the
/// sign-in screen with nothing of the old account left in memory.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'people.dart';
import 'sdk_provider.dart';

/// Holds the app's [ProviderScope]. [restart] swaps it for a fresh one,
/// so every provider (the connection, the conversation list, the router)
/// starts again as on a cold launch.
class SessionRoot extends StatefulWidget {
  const SessionRoot({super.key, required this.child});

  final Widget child;

  static void restart(BuildContext context) =>
      context.findAncestorStateOfType<_SessionRootState>()?._restart();

  @override
  State<SessionRoot> createState() => _SessionRootState();
}

class _SessionRootState extends State<SessionRoot> {
  Key _key = UniqueKey();

  void _restart() => setState(() => _key = UniqueKey());

  @override
  Widget build(BuildContext context) =>
      ProviderScope(key: _key, child: widget.child);
}

/// The key the sign-in screen remembers (server address is kept).
const savedApiKeyPref = 'openhuman_api_key';

/// Sign out of this device. The server address stays filled in; the key
/// does not, so the next launch waits at the sign-in screen.
Future<void> signOut(BuildContext context, WidgetRef ref) async {
  final root = context.findAncestorStateOfType<_SessionRootState>();
  try {
    await ref.read(openHumanClientProvider).disconnect();
  } catch (_) {}
  try {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(savedApiKeyPref);
  } catch (_) {}
  People.instance.clear();
  root?._restart();
}

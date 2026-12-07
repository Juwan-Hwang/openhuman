import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openhuman_client/core/session.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _count = StateProvider<int>((ref) => 0);

class _Probe extends ConsumerWidget {
  const _Probe();
  @override
  Widget build(BuildContext context, WidgetRef ref) => MaterialApp(
        home: Scaffold(
          body: Column(children: [
            Text('n=${ref.watch(_count)}'),
            TextButton(
              onPressed: () => ref.read(_count.notifier).state++,
              child: const Text('inc'),
            ),
            TextButton(
              onPressed: () => signOut(context, ref),
              child: const Text('out'),
            ),
          ]),
        ),
      );
}

void main() {
  testWidgets('sign out forgets the key and starts every provider over',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      savedApiKeyPref: 'android',
      'openhuman_server_url': 'https://oh.juwanh.com',
    });
    await tester.pumpWidget(const SessionRoot(child: _Probe()));
    await tester.tap(find.text('inc'));
    await tester.pump();
    expect(find.text('n=1'), findsOneWidget);

    await tester.tap(find.text('out'));
    await tester.pumpAndSettle();
    expect(find.text('n=0'), findsOneWidget);

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(savedApiKeyPref), isNull);
    expect(prefs.getString('openhuman_server_url'), 'https://oh.juwanh.com');
  });
}

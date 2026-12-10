// The caller's tools in the details pane, across a switch of conversation.
//
// BUG-09: the tool cards had no key, so when the pane moved from one caller
// to another Flutter kept each card's State by position. The third card of
// the new caller (Codex's `list_mcp_resources`) still showed the previous
// caller's open `Bash` form with "npm test" typed in and its result, and
// 执行 sent `{"command": "npm test"}` to `list_mcp_resources` on the wrong
// caller's tool.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openhuman_client/app/theme.dart';
import 'package:openhuman_client/core/sdk_provider.dart';
import 'package:openhuman_client/features/chat/agent_runtime_panel.dart';
import 'package:openhuman_sdk_dart/openhuman.dart' as oh;

import 'visual/harness.dart';

class _Calls extends FakeClient {
  final invoked = <Map<String, dynamic>>[];

  @override
  Future<String> invokeTool(
    String conversationId,
    String toolId,
    dynamic input, {
    String? text,
    String? target,
    String? invocationId,
  }) async {
    invoked.add({
      'conversation': conversationId,
      'tool': toolId,
      'input': input,
    });
    return invocationId ?? 'inv_test';
  }
}

Map<String, dynamic> _tool(String id, String field) => {
  'id': id,
  'name': id,
  'description': id,
  'input_schema': {
    'type': 'object',
    'properties': {
      field: {'type': 'string', 'description': '$field of $id'},
    },
    'required': [field],
  },
};

final _leo = oh.CapabilityUpdatedData(
  agentId: 'agt_leo',
  capabilities: [
    _tool('Agent', 'prompt'),
    _tool('AskUserQuestion', 'questions'),
    _tool('Bash', 'command'),
  ],
);
final _mia = oh.CapabilityUpdatedData(
  agentId: 'agt_mia',
  capabilities: [
    _tool('exec_command', 'cmd'),
    _tool('write_stdin', 'chars'),
    _tool('list_mcp_resources', 'server'),
  ],
);

void main() {
  testWidgets(
    'switching caller gives the new caller its own, fresh tool cards',
    (tester) async {
      tester.view.physicalSize = const Size(420, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final fake = _Calls();
      final c = ProviderContainer(
        overrides: [
          openHumanClientProvider.overrideWithValue(fake),
          connectionStateProvider.overrideWith(
            (ref) => Stream.value(oh.ConnectionState.connected),
          ),
        ],
      );
      addTearDown(c.dispose);
      final data = ValueNotifier(_leo);
      c.read(activeConversationIdProvider.notifier).state = 'cnv_leo';
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: MaterialApp(
            theme: darkTheme,
            home: Scaffold(
              body: SingleChildScrollView(
                child: ValueListenableBuilder<oh.CapabilityUpdatedData>(
                  valueListenable: data,
                  builder: (_, d, __) => RuntimeTools(data: d),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Leo's Bash: open it, type a command.
      await tester.tap(find.text('Bash'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, 'npm test');
      await tester.pumpAndSettle();
      expect(find.text('npm test'), findsOneWidget);

      // Alice opens Mia's conversation: the pane now shows Mia's tools.
      c.read(activeConversationIdProvider.notifier).state = 'cnv_mia';
      data.value = _mia;
      await tester.pumpAndSettle();

      expect(find.text('list_mcp_resources'), findsOneWidget);
      // Nothing of Leo's card survives under Mia's tool: no open form, no input.
      expect(find.text('npm test'), findsNothing);
      expect(find.byType(TextField), findsNothing);
      expect(find.textContaining('command of Bash'), findsNothing);

      // And Mia's own tool runs with Mia's own form, on Mia's conversation.
      await tester.tap(find.text('exec_command'));
      await tester.pumpAndSettle();
      expect(find.textContaining('cmd of exec_command'), findsOneWidget);
      await tester.enterText(find.byType(TextField).first, 'cat staging.yaml');
      await tester.pumpAndSettle();
      await tester.tap(find.text('执行'));
      await tester.pumpAndSettle();
      expect(fake.invoked, [
        {
          'conversation': 'cnv_mia',
          'tool': 'exec_command',
          'input': {'cmd': 'cat staging.yaml'},
        },
      ]);
    },
  );
}

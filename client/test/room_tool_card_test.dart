// A group tool call is a card in the timeline: a form from the tool's
// schema (raw JSON as the fallback), sent on the picked caller session,
// settling on its result in place.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openhuman_client/app/theme.dart';
import 'package:openhuman_client/core/room_tools.dart';
import 'package:openhuman_client/core/sdk_provider.dart';
import 'package:openhuman_client/features/chat/agent_runtime_panel.dart';
import 'package:openhuman_client/features/chat/chat_controller.dart';
import 'package:openhuman_client/features/chat/room_panel.dart';
import 'package:openhuman_client/features/chat/stream/message_stream.dart';
import 'package:openhuman_client/features/chat/tool_form.dart';
import 'package:openhuman_sdk_dart/openhuman.dart' as oh;

import 'visual/harness.dart';

const _schema = {
  'type': 'object',
  'properties': {
    'path': {'type': 'string', 'description': 'File to read'},
    'limit': {'type': 'integer'},
    'follow': {'type': 'boolean'},
  },
  'required': ['path'],
};

class _Room extends FakeClient {
  final invoked = <Map<String, dynamic>>[];
  List<Map<String, dynamic>> log = [];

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
      'room': conversationId,
      'tool': toolId,
      'input': input,
      'target': target,
      'id': invocationId,
    });
    return invocationId!;
  }

  @override
  Future<List<Map<String, dynamic>>> listRoomCallers(String roomId) async => [
        {
          'target': 'key_1:333a',
          'key_id': 'key_1',
          'session': '333a',
          'display_name': '1 · 333a',
          'tools': ['read_file', 'run'],
          'live': false,
        },
      ];

  @override
  Future<Map<String, dynamic>> fetchRoomMessages(
    String roomId, {
    int? afterSeq,
    int? limit,
  }) async =>
      {'messages': log};
}

void main() {
  group('ToolFormController', () {
    test('fields become typed input', () {
      final f = ToolFormController(_schema);
      expect(f.raw, isFalse);
      expect(f.canSubmit, isFalse); // path is required
      f.controllerFor('path').text = 'a.txt';
      f.controllerFor('limit').text = '20';
      f.setBool('follow', true);
      expect(f.canSubmit, isTrue);
      expect(f.buildInput(), {'path': 'a.txt', 'limit': 20, 'follow': true});
    });

    test('JSON mode carries the fields over and back', () {
      final f = ToolFormController(_schema);
      f.controllerFor('path').text = 'b.md';
      f.setRaw(true);
      expect(f.rawText.text, contains('"path": "b.md"'));
      f.rawText.text = '{"path": "c.md", "limit": 3}';
      expect(f.buildInput(), {'path': 'c.md', 'limit': 3});
      f.setRaw(false);
      expect(f.controllerFor('path').text, 'c.md');
      expect(f.controllerFor('limit').text, '3');
    });

    test('no schema: raw JSON only, refused while invalid', () {
      final f = ToolFormController(null);
      expect(f.raw, isTrue);
      f.rawText.text = '{bad';
      expect(f.canSubmit, isFalse);
      expect(f.buildInput, throwsFormatException);
      f.rawText.text = '{"q": 1}';
      expect(f.buildInput(), {'q': 1});
    });

    test('schema location: input_schema, parameters, function.parameters', () {
      expect(toolSchemaOf({'input_schema': _schema}), _schema);
      expect(toolSchemaOf({'parameters': _schema}), _schema);
      expect(
        toolSchemaOf({
          'function': {'parameters': _schema},
        }),
        _schema,
      );
      expect(toolSchemaOf({'name': 'x'}), isNull);
    });
  });

  test('a room message carrying tool.invoke is recognised', () {
    final c = roomToolCallOf(
      '{"type":"tool.invoke","invocation_id":"inv_1","tool_id":"run","input":{"cmd":"ls"}}',
    );
    expect(c?.invocationId, 'inv_1');
    expect(c?.toolId, 'run');
    expect(roomToolCallOf('hello'), isNull);
    expect(
        roomPreview(
            '{"type":"tool.invoke","invocation_id":"i","tool_id":"run"}'),
        '[调用工具] run');
  });

  test('a tool declared elsewhere lends the room card its schema', () {
    final d = resolveToolDeclaration('read_file', [
      const oh.CapabilityUpdatedData(agentId: 'agt_x', capabilities: [
        {'name': 'read_file', 'description': 'Read', 'input_schema': _schema},
      ]),
    ]);
    expect(d['input_schema'], _schema);
    expect(resolveToolDeclaration('nope', const [])['input_schema'], isNull);
  });

  testWidgets('card: form → 执行 → room copy → result settles in place',
      (tester) async {
    tester.view.physicalSize = const Size(700, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final fake = _Room();
    final c = ProviderContainer(overrides: [
      openHumanClientProvider.overrideWithValue(fake),
      currentHumanProvider.overrideWith(
        (ref) => const oh.HumanSession(id: 'hum_me', displayName: '黄治文'),
      ),
      connectionStateProvider
          .overrideWith((ref) => Stream.value(oh.ConnectionState.connected)),
    ]);
    addTearDown(c.dispose);
    c.read(chatControllerProvider);
    await c.read(conversationListProvider.notifier).retry();
    c.read(activeConversationIdProvider.notifier).state = 'room_1';

    await tester.pumpWidget(UncontrolledProviderScope(
      container: c,
      child: MaterialApp(
        theme: darkTheme,
        home: Scaffold(
          body: Consumer(builder: (context, ref, _) {
            final absorbed = ref.watch(absorbedToolResultsProvider);
            return MessageStream(
              messages: [
                for (final m in ref.watch(chatControllerProvider))
                  if (!absorbed.contains(m.id)) m,
              ],
              meId: 'hum_me',
            );
          }),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    c.read(chatControllerProvider.notifier).addToolDraft(
          'room_1',
          tool: {'name': 'read_file', 'input_schema': _schema},
          target: 'key_1:333a',
          callerName: '1 · 333a',
        );
    await tester.pumpAndSettle();

    expect(find.text('read_file'), findsOneWidget);
    expect(find.textContaining('在 1 · 333a 上调用'), findsOneWidget);
    final execute = find.byKey(const ValueKey('room-tool-execute'));
    expect(tester.widget<FilledButton>(execute).onPressed, isNull);

    // The required field, as a field rather than a JSON box.
    await tester.enterText(find.byType(TextField).first, 'notes.md');
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(execute).onPressed, isNotNull);
    await tester.tap(execute);
    await tester.pumpAndSettle();

    expect(fake.invoked.single['input'], {'path': 'notes.md'});
    expect(fake.invoked.single['target'], 'key_1:333a');
    expect(fake.invoked.single['room'], 'room_1');
    final invId = fake.invoked.single['id'] as String;
    expect(find.text('结果 · 执行中'), findsOneWidget);

    // The room posts the call back as my message: one card, not two.
    fake.msgs.add(oh.MessageReceivedData(
      conversationId: 'room_1',
      messageId: 'msg_call',
      senderId: 'hum_me',
      senderType: 'human',
      senderName: '黄治文',
      text: '{"type":"tool.invoke","invocation_id":"$invId",'
          '"tool_id":"read_file","input":{"path":"notes.md"}}',
    ));
    await tester.pumpAndSettle();
    expect(find.text('read_file'), findsOneWidget);
    expect(find.textContaining('notes.md'), findsWidgets);

    // The caller answers in the room; the log carries the call id.
    fake.log = [
      {
        'id': 'msg_res',
        'text': '# Notes\nhello',
        'metadata': {'openai_role': 'tool', 'tool_call_id': invId},
      },
    ];
    fake.msgs.add(const oh.MessageReceivedData(
      conversationId: 'room_1',
      messageId: 'msg_res',
      senderId: 'agt_1',
      senderType: 'agent',
      senderName: '1 · 333a',
      text: '# Notes\nhello',
    ));
    await tester.pumpAndSettle();

    expect(find.text('结果 · 已完成'), findsOneWidget);
    expect(find.text('# Notes\nhello'), findsOneWidget); // inside the card
    expect(c.read(absorbedToolResultsProvider), contains('msg_res'));
  });

  testWidgets('a refused call settles as an error with the reason',
      (tester) async {
    final fake = _Room();
    final c = ProviderContainer(overrides: [
      openHumanClientProvider.overrideWithValue(fake),
      currentHumanProvider.overrideWith(
        (ref) => const oh.HumanSession(id: 'hum_me', displayName: '黄治文'),
      ),
    ]);
    addTearDown(c.dispose);
    final tools = c.read(toolInvocationsProvider.notifier);
    tools.addPending('inv_9', 'run', 'run', roomId: 'room_1');
    fake.raw.add(oh.OpenHumanEvent(
      eventId: 'evt_9',
      eventType: 'error',
      conversationId: 'room_1',
      timestamp: DateTime.now(),
      data: const {'code': 'target_not_found', 'message': 'gone'},
    ));
    await tester.pump();
    final s = c.read(toolInvocationsProvider)['inv_9']!;
    expect(s.status, 'error');
    expect(s.error, '对方不在线');
  });

  testWidgets('room sheet: picking a tool opens its card in the timeline',
      (tester) async {
    tester.view.physicalSize = const Size(700, 3000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final fake = _Room();
    final c = ProviderContainer(overrides: [
      openHumanClientProvider.overrideWithValue(fake),
      currentHumanProvider.overrideWith(
        (ref) => const oh.HumanSession(id: 'hum_me', displayName: '黄治文'),
      ),
      connectionStateProvider
          .overrideWith((ref) => Stream.value(oh.ConnectionState.connected)),
    ]);
    addTearDown(c.dispose);
    c.read(chatControllerProvider);
    await c.read(conversationListProvider.notifier).retry();
    c.read(activeConversationIdProvider.notifier).state = 'room_1';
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
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester
        .tap(find.byKey(const ValueKey('room-caller-invoke-key_1:333a')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('room-tool-run')));
    await tester.pumpAndSettle();

    expect(find.text('已连接的工具'), findsNothing); // the sheet closed
    final draft = c.read(chatControllerProvider).first;
    final meta = draft.metadata?['toolDraft'] as Map;
    expect(meta['target'], 'key_1:333a');
    expect((meta['tool'] as Map)['name'], 'run');
    expect(fake.invoked, isEmpty); // nothing runs until 执行
  });
}

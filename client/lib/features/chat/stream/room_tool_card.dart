/// A tool call in a group's timeline, as a card.
///
/// The owner opens one from the room sheet (已连接的工具 → a tool): the
/// card sits in the stream with the tool's parameters as a form built
/// from its JSON schema (raw JSON as the fallback), runs on the caller
/// session picked there, and settles on its result in place — the same
/// form and result view the 1:1 details pane uses. The room's own copy
/// of the call (the server posts it as a message) draws as the same card,
/// for every member and when history is reopened.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_chat_types/flutter_chat_types.dart' as types;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:openhuman_sdk_dart/openhuman.dart' as oh;

import '../../../app/theme.dart';
import '../../../core/room_tools.dart';
import '../../../core/sdk_provider.dart';
import '../agent_runtime_panel.dart';
import '../chat_controller.dart';
import '../message_adapter.dart';
import '../tool_form.dart';
import '../tool_labels.dart';

class RoomToolCard extends ConsumerStatefulWidget {
  const RoomToolCard({super.key, required this.message});

  /// A local draft ([kToolDraft]) or the room's `tool.invoke` message.
  final types.TextMessage message;

  @override
  ConsumerState<RoomToolCard> createState() => _RoomToolCardState();
}

class _RoomToolCardState extends ConsumerState<RoomToolCard> {
  ToolFormController? _form;
  bool _sending = false;

  Map<String, dynamic>? get _draft {
    final d = widget.message.metadata?[kToolDraft];
    return d is Map ? d.cast<String, dynamic>() : null;
  }

  Map<String, dynamic> get _tool {
    final t = _draft?['tool'];
    return t is Map ? t.cast<String, dynamic>() : const {};
  }

  ({String invocationId, String toolId, dynamic input})? get _call =>
      roomToolCallOf(widget.message.text);

  String? get _invocationId =>
      _draft?['invocation'] as String? ?? _call?.invocationId;

  String get _toolName =>
      _tool['name'] as String? ??
      _tool['id'] as String? ??
      _call?.toolId ??
      '工具';

  String? get _roomId =>
      _draft?['room'] as String? ?? ref.read(activeConversationIdProvider);

  @override
  void initState() {
    super.initState();
    if (_draft != null && _invocationId == null) {
      _form = ToolFormController(toolSchemaOf(_tool))..addListener(_changed);
    }
    // A call from history or another member: follow it to its result.
    final call = _call;
    final room = _roomId;
    if (call != null && room != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        ref.read(toolInvocationsProvider.notifier).watchRoomCall(
              room,
              call.invocationId,
              call.toolId,
              input: call.input,
            );
      });
    }
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _form?.removeListener(_changed);
    _form?.dispose();
    super.dispose();
  }

  Future<void> _execute() async {
    final form = _form;
    final room = _roomId;
    if (form == null || room == null || _sending) return;
    final Map<String, dynamic> input;
    try {
      input = form.buildInput();
    } on FormatException {
      return; // The field already says the JSON is invalid.
    }
    setState(() => _sending = true);
    final invId = 'inv_${DateTime.now().microsecondsSinceEpoch}';
    final target = _draft?['target'] as String?;
    final toolId = _tool['id'] as String? ?? _toolName;
    final tools = ref.read(toolInvocationsProvider.notifier);
    tools.addPending(
      invId,
      toolId,
      _toolName,
      roomId: room,
      target: target,
      callerName: _draft?['caller'] as String?,
      input: input,
    );
    ref
        .read(chatControllerProvider.notifier)
        .markToolDraftSent(room, widget.message.id, invId);
    try {
      await ref.read(openHumanClientProvider).invokeTool(
            room,
            toolId,
            input,
            target: target,
            invocationId: invId,
          );
    } catch (e) {
      final t = e.toString();
      tools.settle(
        invId,
        'error',
        error: t.contains('not connected') ? '连接已断开' : '无法执行',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final invId = _invocationId;
    final state =
        invId == null ? null : ref.watch(toolInvocationsProvider)[invId];
    final caller = _draft?['caller'] as String? ?? state?.callerName;
    final input = state?.input ?? _call?.input;
    final drafting = invId == null && _form != null;
    final connected = ref.watch(connectionStateProvider).valueOrNull ==
        oh.ConnectionState.connected;

    return ConstrainedBox(
      key: ValueKey('room-tool-card-${invId ?? widget.message.id}'),
      constraints: const BoxConstraints(maxWidth: 480),
      child: Container(
        decoration: BoxDecoration(
          color: Dk.p1,
          borderRadius: BorderRadius.circular(Rd.lg),
          border: Border.all(
            color: state?.status == 'success'
                ? Dk.ok.withValues(alpha: 0.35)
                : state?.status == 'error'
                    ? Dk.danger.withValues(alpha: 0.4)
                    : Dk.line2,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            _head(caller, state, drafting),
            Divider(height: 1, color: Dk.line),
            Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: drafting
                    ? [
                        if ((_tool['description'] as String?)?.isNotEmpty ??
                            false) ...[
                          Text(
                            _tool['description'] as String,
                            style: Ty.small.copyWith(
                              color: Dk.t2,
                              fontSize: 11.5,
                              height: 1.4,
                            ),
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                          ),
                          const SizedBox(height: 10),
                        ],
                        ToolForm(controller: _form!),
                        const SizedBox(height: 8),
                        SizedBox(
                          width: double.infinity,
                          child: FilledButton.icon(
                            key: const ValueKey('room-tool-execute'),
                            onPressed:
                                connected && _form!.canSubmit ? _execute : null,
                            icon: const Icon(Icons.play_arrow, size: 18),
                            label: Text(connected ? '执行' : '未连接'),
                          ),
                        ),
                      ]
                    : [
                        if (_hasInput(input)) ...[
                          _Params(input: input),
                          const SizedBox(height: 10),
                        ],
                        if (state != null)
                          ToolResultView(state: state)
                        else
                          Text(
                            '已调用',
                            style: Ty.small.copyWith(color: Dk.t3),
                          ),
                      ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  bool _hasInput(dynamic input) =>
      input != null && !(input is Map && input.isEmpty);

  Widget _head(String? caller, ToolInvocationState? state, bool drafting) {
    final category = toolCategory(_toolName);
    final sub = [
      if (caller != null) '在 $caller 上调用' else '调用工具',
      if (category != '工具') category,
    ].join(' · ');
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 6, 10),
      child: Row(
        children: [
          Container(
            width: 30,
            height: 30,
            decoration: BoxDecoration(
              color: Dk.blueFloor,
              borderRadius: BorderRadius.circular(Rd.sm),
              border: Border.all(color: Dk.blueLine),
            ),
            child: Icon(Icons.extension_outlined, size: 15, color: Dk.blue),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _toolName,
                  style: Ty.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 3),
                Text(
                  sub,
                  style: Ty.small.copyWith(fontSize: 11.5, color: Dk.t3),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          if (state != null) ...[
            ToolStatusDot(status: state.status),
            const SizedBox(width: 6),
          ],
          if (drafting)
            IconButton(
              key: const ValueKey('room-tool-cancel'),
              tooltip: '取消',
              visualDensity: VisualDensity.compact,
              icon: Icon(Icons.close, size: 16, color: Dk.t3),
              onPressed: () {
                final room = _roomId;
                if (room == null) return;
                ref
                    .read(chatControllerProvider.notifier)
                    .removeToolDraft(room, widget.message.id);
              },
            )
          else
            const SizedBox(width: 6),
        ],
      ),
    );
  }
}

/// What the call was given, folded to a few lines.
class _Params extends StatelessWidget {
  const _Params({required this.input});
  final dynamic input;

  @override
  Widget build(BuildContext context) {
    final lines = <String>[];
    if (input is Map) {
      for (final e in (input as Map).entries) {
        final v = e.value is String ? e.value as String : jsonEncode(e.value);
        lines.add('${parameterLabel('${e.key}')}：$v');
      }
    } else {
      lines.add(jsonEncode(input));
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          '参数',
          style: Ty.small.copyWith(fontSize: 11.5, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 4),
        Text(
          lines.join('\n'),
          style: Ty.small.copyWith(
            fontFamily: 'GeistMono',
            fontFamilyFallback: const ['NotoSansSC'],
            fontSize: 11,
            color: Dk.t2,
          ),
          maxLines: 6,
          overflow: TextOverflow.ellipsis,
        ),
      ],
    );
  }
}

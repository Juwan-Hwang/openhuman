/// The other side's tools — what their tool declared it can do — and the
/// invoker behind each one, embedded in the details pane.
///
/// Tools are **interactive**: click to expand a form, fill in parameters,
/// click "Execute" → sends `tool.invoke` via WS → result displayed inline.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import 'tool_form.dart';
import 'tool_labels.dart';
import 'package:openhuman_client/app/theme.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:openhuman_sdk_dart/openhuman.dart' as oh;

import '../../core/room_tools.dart';
import '../../core/sdk_provider.dart';

// ═══════════════════════════════════════════════════════════════
//  Pending tool invocations — state shared between panel & result
// ═══════════════════════════════════════════════════════════════

/// A pending tool invocation result, tracked by invocation_id.
class ToolInvocationState {
  ToolInvocationState({
    required this.toolId,
    required this.toolName,
    this.status = 'pending',
    this.roomId,
    this.target,
    this.callerName,
    this.input,
  });

  final String toolId;
  final String toolName;
  String status; // 'pending', 'success', 'error', 'timeout'
  dynamic output;
  String? error;

  /// Group calls: the room, the caller session it runs on, and what it
  /// was given.
  final String? roomId;
  final String? target;
  final String? callerName;
  final dynamic input;

  /// The room echoed the call back as a message: the server took it.
  bool echoed = false;

  bool get settled => status != 'pending';
}

/// Room messages that were a tool's result and now sit inside the call's
/// card, so the timeline does not show them twice.
final absorbedToolResultsProvider =
    StateProvider<Set<String>>((ref) => const {});

/// Provider tracking pending tool invocations.
final toolInvocationsProvider = StateNotifierProvider<ToolInvocationNotifier,
    Map<String, ToolInvocationState>>((ref) {
  return ToolInvocationNotifier(ref);
});

class ToolInvocationNotifier
    extends StateNotifier<Map<String, ToolInvocationState>> {
  ToolInvocationNotifier(this._ref) : super(const {}) {
    final client = _ref.read(openHumanClientProvider);
    _sub = client.toolResults.listen(_onResult);
    _msgSub = client.messages.listen(_onMessage);
    _rawSub = client.rawEvents.listen(_onRaw);
  }

  final Ref _ref;
  late final StreamSubscription<oh.ToolResultData> _sub;
  late final StreamSubscription<oh.MessageReceivedData> _msgSub;
  late final StreamSubscription<oh.OpenHumanEvent> _rawSub;

  void _onResult(oh.ToolResultData result) {
    settle(
      result.invocationId,
      result.status,
      output: result.output,
      error: result.error,
    );
  }

  void addPending(
    String invocationId,
    String toolId,
    String toolName, {
    String? roomId,
    String? target,
    String? callerName,
    dynamic input,
  }) {
    state = {
      ...state,
      invocationId: ToolInvocationState(
        toolId: toolId,
        toolName: toolName,
        roomId: roomId,
        target: target,
        callerName: callerName,
        input: input,
      ),
    };
  }

  /// The call ended: its card settles on this.
  void settle(String invocationId, String status,
      {dynamic output, String? error}) {
    final existing = state[invocationId];
    if (existing == null) return;
    existing.status = status;
    existing.output = output;
    existing.error = error;
    state = Map<String, ToolInvocationState>.from(state);
  }

  // ── Group calls ──
  //
  // A room has no `tool.result` event: the call is posted into the room
  // as a message, and the caller's result comes back as a room message
  // carrying the call id in its metadata (only the room log endpoint
  // shows metadata). So when someone speaks from their tool in a room with a call still
  // open, the log is read and the result matched by id.

  final Set<String> _scanning = {};
  final Set<String> _rescan = {};

  void _onMessage(oh.MessageReceivedData m) {
    final call = roomToolCallOf(m.text);
    if (call != null) {
      final s = state[call.invocationId];
      if (s != null && !s.echoed) {
        s.echoed = true;
        state = Map<String, ToolInvocationState>.from(state);
      }
      return;
    }
    if (m.senderType != 'agent') return;
    if (_pendingIn(m.conversationId).isEmpty) return;
    unawaited(scanRoom(m.conversationId));
  }

  Iterable<MapEntry<String, ToolInvocationState>> _pendingIn(String roomId) =>
      state.entries.where((e) => e.value.roomId == roomId && !e.value.settled);

  /// The server refused a room call before posting it.
  void _onRaw(oh.OpenHumanEvent e) {
    if (e.eventType != 'error') return;
    final code = e.data['code'] as String? ?? '';
    const refusals = {
      'tool_not_found',
      'target_not_found',
      'target_required',
      'owner_only',
      'not_a_member',
    };
    if (!refusals.contains(code)) return;
    // The newest call here the room has not echoed yet.
    final open =
        _pendingIn(e.conversationId).where((x) => !x.value.echoed).toList();
    if (open.isEmpty) return;
    settle(
      open.last.key,
      'error',
      error: serverNotice(code, e.data['message'] as String? ?? ''),
    );
  }

  /// A call seen in history (or on another member's screen): track it so
  /// its card can settle from the log too.
  void watchRoomCall(String roomId, String invocationId, String toolId,
      {dynamic input}) {
    if (state.containsKey(invocationId)) return;
    addPending(invocationId, toolId, toolId, roomId: roomId, input: input);
    state[invocationId]!.echoed = true;
    unawaited(scanRoom(roomId));
  }

  /// Read the room log and settle every open call whose result is in it.
  Future<void> scanRoom(String roomId) async {
    if (_scanning.contains(roomId)) {
      _rescan.add(roomId);
      return;
    }
    _scanning.add(roomId);
    try {
      do {
        _rescan.remove(roomId);
        final res =
            await _ref.read(openHumanClientProvider).fetchRoomMessages(roomId);
        if (!mounted) return;
        _match(roomId, (res['messages'] as List?) ?? const []);
      } while (_rescan.contains(roomId));
    } catch (e) {
      debugPrint('[Tools] room log read failed: $e');
    } finally {
      _scanning.remove(roomId);
    }
  }

  void _match(String roomId, List<dynamic> log) {
    final open = Map.fromEntries(_pendingIn(roomId));
    if (open.isEmpty) return;
    final absorbed = <String>{};
    for (final raw in log) {
      if (raw is! Map) continue;
      final meta = (raw['metadata'] as Map?) ?? const {};
      if (meta['openai_role'] != 'tool') continue;
      final callId = meta['tool_call_id'] as String?;
      var id = callId != null && open.containsKey(callId) ? callId : null;
      // A client that rewrote the call id: pair by tool name when only
      // one call of that tool is open.
      if (id == null) {
        final tool = meta['echo_tool'] as String?;
        final same = open.entries.where((e) => e.value.toolId == tool).toList();
        if (tool != null && same.length == 1) id = same.single.key;
      }
      if (id == null) continue;
      final text = raw['text'] as String? ?? '';
      dynamic output = text;
      try {
        final t = text.trim();
        if (t.startsWith('{') || t.startsWith('[')) output = jsonDecode(t);
      } on FormatException {
        // Plain text stays text.
      }
      settle(id, 'success', output: output);
      open.remove(id);
      final mid = raw['id'];
      if (mid is String) absorbed.add(mid);
      if (open.isEmpty) break;
    }
    if (absorbed.isNotEmpty) {
      _ref.read(absorbedToolResultsProvider.notifier).state = {
        ..._ref.read(absorbedToolResultsProvider),
        ...absorbed,
      };
    }
  }

  @override
  void dispose() {
    _sub.cancel();
    _msgSub.cancel();
    _rawSub.cancel();
    super.dispose();
  }
}

// ═══════════════════════════════════════════════════════════════
//  Agent Runtime Panel
// ═══════════════════════════════════════════════════════════════

/// The tools a caller declared, their system prompt and model — the
/// technical half of the details pane, embedded there under a fold.
class RuntimeTools extends ConsumerWidget {
  const RuntimeTools({super.key, required this.data});

  final oh.CapabilityUpdatedData data;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final ctx = data.context;
    final prompt = ctx?['system_prompt'];
    // Watched, not read: the pane outlives a switch of conversation.
    final conversationId = ref.watch(activeConversationIdProvider);
    final model = ctx?['model'];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (data.capabilities.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: Sp.x2),
            child: Text(
              '无可用工具',
              style: Ty.small.copyWith(color: Dk.t3, fontSize: 12),
            ),
          )
        else
          for (final cap in data.capabilities)
            _ToolCard(
              // One card per (caller, tool). Without a key Flutter reused
              // each card's State by position when the pane switched to
              // another caller: the third card kept the previous caller's
              // open form, its typed input and its result, under the new
              // caller's tool name, and 执行 sent that input to that tool.
              key: ValueKey(
                'tool:${data.agentId}:$conversationId:'
                '${cap['id'] ?? cap['name']}',
              ),
              capability: cap,
              theme: theme,
              conversationId: conversationId,
            ),
        if (prompt != null) ...[
          const SizedBox(height: Sp.x2),
          _SystemPromptButton(prompt: prompt.toString(), theme: theme),
        ],
        if (model != null) ...[
          const SizedBox(height: Sp.x3),
          _InfoRow(
            label: '模型',
            value: model is Map
                ? (model['name'] as String? ?? model.toString())
                : model.toString(),
            icon: Icons.memory,
          ),
        ],
      ],
    );
  }
}

// ═══════════════════════════════════════════════════════════════
//  Tool Card — collapsed by default, expand → form with inputs
// ═══════════════════════════════════════════════════════════════

class _ToolCard extends ConsumerStatefulWidget {
  const _ToolCard({
    super.key,
    required this.capability,
    required this.theme,
    required this.conversationId,
  });

  final Map<String, dynamic> capability;
  final ThemeData theme;
  final String? conversationId;

  @override
  ConsumerState<_ToolCard> createState() => _ToolCardState();
}

class _ToolCardState extends ConsumerState<_ToolCard> {
  bool _expanded = false;
  late final ToolFormController _form =
      ToolFormController(toolSchemaOf(widget.capability) ?? const {});
  String? _invocationId;

  String get _toolName =>
      widget.capability['name'] as String? ??
      widget.capability['id'] as String? ??
      'unknown';
  String get _toolId => widget.capability['id'] as String? ?? _toolName;

  /// What the tool is for, in words, plus how much it wants from you.
  String get _toolGloss {
    // The section is already headed 工具: only a real category adds news.
    final category = toolCategory(_toolName);
    final total = _form.properties.length;
    final needed = _form.required.length;
    final ask = total == 0
        ? ''
        : needed == 0
            ? '$total 项可选'
            : '$needed 项必填';
    return [if (category != '工具') category, if (ask.isNotEmpty) ask]
        .join(' · ');
  }

  @override
  void initState() {
    super.initState();
    // The execute button follows what is filled in.
    _form.addListener(_changed);
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _form.removeListener(_changed);
    _form.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final category = widget.capability['category'] as String?;
    final invocations = ref.watch(toolInvocationsProvider);
    final connected = ref.watch(connectionStateProvider).valueOrNull ==
        oh.ConnectionState.connected;
    final invState = _invocationId != null ? invocations[_invocationId] : null;

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: _expanded ? Dk.p2 : Dk.p1,
        borderRadius: BorderRadius.circular(Rd.lg),
        border: Border.all(
          // Status stays readable at a glance without shouting.
          color: invState?.status == 'success'
              ? Dk.ok.withValues(alpha: 0.35)
              : invState?.status == 'error'
                  ? Dk.danger.withValues(alpha: 0.4)
                  : _expanded
                      ? Dk.line2
                      : Dk.line,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // ── Header (always visible) ──
          InkWell(
            onTap: () => setState(() => _expanded = !_expanded),
            borderRadius: BorderRadius.circular(Rd.md),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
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
                    child: Icon(
                      _categoryIcon(category),
                      size: 15,
                      color: Dk.blue,
                    ),
                  ),
                  const SizedBox(width: 12),
                  // The tool's own identifier stays — it is how the
                  // agent names it — with a plain-language gloss beneath.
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
                        if (_toolGloss.isNotEmpty) ...[
                          const SizedBox(height: 3),
                          Text(
                            _toolGloss,
                            style: Ty.small.copyWith(
                              fontSize: 11.5,
                              color: Dk.t3,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (invState != null) ...[
                    ToolStatusDot(status: invState.status),
                    const SizedBox(width: 6),
                  ],
                  AnimatedRotation(
                    turns: _expanded ? 0.5 : 0,
                    duration: Mo.base,
                    curve: Mo.expo,
                    child: Icon(
                      Icons.expand_more_rounded,
                      size: 18,
                      color: Dk.t3,
                    ),
                  ),
                ],
              ),
            ),
          ),
          // ── Expanded form ──
          if (_expanded) ...[
            Divider(height: 1, color: Dk.line),
            Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ToolForm(controller: _form),
                  const SizedBox(height: 12),
                  // Execute button. Disabled while the socket is down,
                  // with the reason on the button rather than discovered
                  // by pressing it.
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: connected && _canExecute() ? _execute : null,
                      icon: const Icon(Icons.play_arrow, size: 18),
                      label: Text(connected ? '执行' : '未连接'),
                    ),
                  ),
                  // Result
                  if (invState != null) ...[
                    const SizedBox(height: 12),
                    ToolResultView(state: invState),
                  ],
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  bool _canExecute() {
    // Try to get conversationId from the provider, or from SDK's active list.
    final convId = widget.conversationId ?? _sdkConversationId();
    if (convId == null) return false;
    return _form.canSubmit;
  }

  String? _sdkConversationId() {
    final client = ref.read(openHumanClientProvider);
    final convs = client.activeConversations;
    return convs.isNotEmpty ? convs.first : null;
  }

  Future<void> _execute() async {
    final conversationId = widget.conversationId ?? _sdkConversationId();
    if (conversationId == null) return;

    // The idle connection gets reaped upstream, and sending over a dead
    // socket throws. Uncaught, that killed the whole app rather than
    // failing this one call.
    final connection = ref.read(connectionStateProvider).valueOrNull;
    if (connection != oh.ConnectionState.connected) {
      _showError('未连接');
      return;
    }

    final Map<String, dynamic> input;
    try {
      input = _form.buildInput();
    } on FormatException {
      _showError('JSON 无效');
      return;
    }

    final invId = 'inv_${DateTime.now().microsecondsSinceEpoch}';
    setState(() => _invocationId = invId);

    ref
        .read(toolInvocationsProvider.notifier)
        .addPending(invId, _toolId, _toolName);

    // `invokeTool` is async, so a failure arrives as a rejected Future —
    // without the await this try/catch never sees it, and an unhandled
    // Future error takes the application down.
    try {
      await ref
          .read(openHumanClientProvider)
          .invokeTool(conversationId, _toolId, input, invocationId: invId);
    } catch (e) {
      if (!mounted) return;
      setState(() => _invocationId = null);
      _showError('无法执行：${_messageFor(e)}');
    }
  }

  void _showError(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  /// Sending is the only step that can realistically fail here, and its
  /// exception names the connection rather than anything actionable.
  String _messageFor(Object error) {
    final text = error.toString();
    if (text.contains('not connected')) return '连接已断开';
    return text.replaceFirst(RegExp(r'^[^:]*:\s*'), '');
  }

  IconData _categoryIcon(String? category) {
    return switch (category) {
      'terminal' || 'shell' => Icons.terminal_rounded,
      'filesystem' || 'fs' || 'file' => Icons.folder_outlined,
      'git' || 'vcs' => Icons.commit_rounded,
      'web' || 'browser' => Icons.language_rounded,
      'subagent' => Icons.account_tree_outlined,
      'task_management' => Icons.task_alt_rounded,
      'ui' => Icons.web_outlined,
      'communication' => Icons.chat_bubble_outline_rounded,
      'skill' => Icons.school_outlined,
      'scheduling' => Icons.schedule_rounded,
      'search' => Icons.search_rounded,
      _ => Icons.extension_outlined,
    };
  }
}

// ═══════════════════════════════════════════════════════════════
//  System Prompt Button → opens full screen
// ═══════════════════════════════════════════════════════════════

class _SystemPromptButton extends StatelessWidget {
  const _SystemPromptButton({required this.prompt, required this.theme});
  final String prompt;
  final ThemeData theme;

  @override
  Widget build(BuildContext context) {
    final lineCount = '\n'.allMatches(prompt).length + 1;
    return SizedBox(
      width: double.infinity,
      child: OutlinedButton.icon(
        onPressed: () => _openFullScreen(context),
        icon: Icon(Icons.description_outlined, size: 18, color: Dk.t2),
        label: Text('显示全部（$lineCount 行）'),
        style: OutlinedButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        ),
      ),
    );
  }

  void _openFullScreen(BuildContext context) {
    Navigator.of(context).push(
      PageRouteBuilder(
        pageBuilder: (_, anim, __) => _SystemPromptFullScreen(prompt: prompt),
        transitionsBuilder: (_, anim, __, child) =>
            FadeTransition(opacity: anim, child: child),
      ),
    );
  }
}

class _SystemPromptFullScreen extends StatelessWidget {
  const _SystemPromptFullScreen({required this.prompt});
  final String prompt;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('系统提示词'),
        actions: [
          IconButton(
            icon: const Icon(Icons.copy_outlined),
            tooltip: 'Copy',
            onPressed: () {
              Clipboard.setData(ClipboardData(text: prompt));
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  content: Text('已复制'),
                  duration: Duration(seconds: 2),
                ),
              );
            },
          ),
        ],
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: SelectableText(
            prompt,
            style: Ty.body.copyWith(
              fontFamily: 'GeistMono',
              fontFamilyFallback: const ['NotoSansSC'],
              fontSize: 13,
              height: 1.7,
            ),
          ),
        ),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════
//  Small reusable widgets
// ═══════════════════════════════════════════════════════════════

class _InfoRow extends StatelessWidget {
  const _InfoRow({
    required this.label,
    required this.value,
    required this.icon,
  });
  final String label;
  final String value;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: Dk.bg,
        borderRadius: BorderRadius.circular(Rd.md),
        border: Border.all(color: Dk.line),
      ),
      child: Row(
        children: [
          Text(label, style: Ty.label),
          const SizedBox(width: Sp.x3),
          Expanded(
            child: SelectableText(
              value,
              style: Ty.code.copyWith(color: Dk.t1, height: 1.3),
              maxLines: 1,
            ),
          ),
          Icon(icon, size: 14, color: Dk.t4),
        ],
      ),
    );
  }
}

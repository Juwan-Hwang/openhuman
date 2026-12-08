/// A tool's parameters as a form built from its JSON schema, with raw
/// JSON as the fallback, and the result it settles on. Shared by the 1:1
/// details pane and the group timeline's tool cards.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:openhuman_client/app/theme.dart';

import 'agent_runtime_panel.dart' show ToolInvocationState;
import 'tool_labels.dart';

/// Where a tool's argument schema sits on a declaration: Anthropic's
/// `input_schema`, OpenAI's `parameters` or `function.parameters`.
Map<String, dynamic>? toolSchemaOf(Map<String, dynamic>? tool) {
  if (tool == null) return null;
  final s = tool['input_schema'] ??
      tool['parameters'] ??
      (tool['function'] is Map
          ? (tool['function'] as Map)['parameters']
          : null);
  return s is Map ? s.cast<String, dynamic>() : null;
}

/// The values a tool form holds, and the input they make.
class ToolFormController extends ChangeNotifier {
  ToolFormController(this.schema) : raw = schema == null {
    rawText.addListener(notifyListeners);
  }

  /// The tool's argument schema; null when it was not declared to us,
  /// and only raw JSON can be written.
  final Map<String, dynamic>? schema;

  Map<String, dynamic> get properties =>
      (schema?['properties'] as Map?)?.cast<String, dynamic>() ?? const {};

  List<String> get required =>
      (schema?['required'] as List?)?.map((e) => e.toString()).toList() ??
      const [];

  bool get hasSchema => schema != null;

  final Map<String, TextEditingController> _controllers = {};
  final Map<String, bool> boolValues = {};
  bool showOptional = false;

  /// Writing the input as JSON instead of the fields.
  bool raw;
  final TextEditingController rawText = TextEditingController(text: '{}');

  TextEditingController controllerFor(String name) =>
      _controllers.putIfAbsent(name, () {
        final c = TextEditingController();
        c.addListener(notifyListeners);
        return c;
      });

  void setBool(String name, bool v) {
    boolValues[name] = v;
    notifyListeners();
  }

  void toggleOptional() {
    showOptional = !showOptional;
    notifyListeners();
  }

  /// Switch between the fields and JSON, carrying what was filled in.
  void setRaw(bool v) {
    if (v == raw) return;
    if (v) {
      rawText.text = const JsonEncoder.withIndent('  ').convert(fields());
    } else {
      final parsed = _tryRaw();
      if (parsed != null) {
        for (final e in parsed.entries) {
          final def = properties[e.key];
          if (def is! Map) continue;
          if (def['type'] == 'boolean') {
            boolValues[e.key] = e.value == true;
          } else if (e.value is List) {
            controllerFor(e.key).text = (e.value as List).join(', ');
          } else if (e.value != null) {
            controllerFor(e.key).text = '${e.value}';
          }
        }
      }
    }
    raw = v;
    notifyListeners();
  }

  Map<String, dynamic>? _tryRaw() {
    final t = rawText.text.trim();
    if (t.isEmpty) return const {};
    try {
      final v = jsonDecode(t);
      return v is Map<String, dynamic> ? v : null;
    } on FormatException {
      return null;
    }
  }

  /// The raw JSON does not parse to an object.
  bool get rawInvalid => raw && _tryRaw() == null;

  bool get canSubmit {
    if (raw) return !rawInvalid;
    for (final name in required) {
      final def = properties[name];
      if (def is! Map) continue;
      if ((def['type'] as String? ?? 'string') == 'boolean') continue;
      if (controllerFor(name).text.trim().isEmpty) return false;
    }
    return true;
  }

  /// The input from the fields, by schema type.
  Map<String, dynamic> fields() {
    final input = <String, dynamic>{};
    for (final entry in properties.entries) {
      final name = entry.key;
      final def = entry.value is Map
          ? (entry.value as Map).cast<String, dynamic>()
          : const <String, dynamic>{};
      final type = def['type'] as String? ?? 'string';
      if (type == 'boolean') {
        if (boolValues.containsKey(name) || required.contains(name)) {
          input[name] = boolValues[name] ?? false;
        }
        continue;
      }
      final text = controllerFor(name).text.trim();
      if (text.isEmpty) continue;
      if (type == 'integer' || type == 'number') {
        final n =
            type == 'integer' ? int.tryParse(text) : double.tryParse(text);
        if (n != null) input[name] = n;
      } else if (type == 'array') {
        // Arrays are entered as comma-separated values.
        input[name] = text
            .split(',')
            .map((e) => e.trim())
            .where((e) => e.isNotEmpty)
            .toList();
      } else if (type == 'object') {
        try {
          input[name] = jsonDecode(text);
        } on FormatException {
          input[name] = text;
        }
      } else {
        input[name] = text;
      }
    }
    return input;
  }

  /// What goes to the tool. Throws [FormatException] for bad raw JSON.
  Map<String, dynamic> buildInput() {
    if (!raw) return fields();
    final v = _tryRaw();
    if (v == null) throw const FormatException('JSON 无效');
    return v;
  }

  @override
  void dispose() {
    for (final c in _controllers.values) {
      c.dispose();
    }
    rawText.dispose();
    super.dispose();
  }
}

/// The form: required fields, optional ones folded, and a switch to JSON.
class ToolForm extends StatelessWidget {
  const ToolForm({super.key, required this.controller});
  final ToolFormController controller;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (controller.raw) _raw() else ..._fields(),
          _modeSwitch(),
        ],
      ),
    );
  }

  Widget _raw() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (!controller.hasSchema)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Text(
              '对方未提供参数说明，请以 JSON 填写参数',
              style: Ty.small.copyWith(color: Dk.t2, fontSize: 11.5),
            ),
          ),
        TextField(
          key: const ValueKey('tool-form-json'),
          controller: controller.rawText,
          minLines: 3,
          maxLines: 10,
          style: Ty.small.copyWith(
            fontFamily: 'GeistMono',
            fontFamilyFallback: const ['NotoSansSC'],
            fontSize: 12,
          ),
          decoration: InputDecoration(
            isDense: true,
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            border:
                OutlineInputBorder(borderRadius: BorderRadius.circular(Rd.sm)),
            labelText: '参数（JSON）',
            errorText: controller.rawInvalid ? 'JSON 无效' : null,
          ),
        ),
      ],
    );
  }

  Widget _modeSwitch() {
    // Without a schema there is no form to go back to.
    if (!controller.hasSchema) return const SizedBox.shrink();
    return Align(
      alignment: Alignment.centerLeft,
      child: TextButton(
        key: const ValueKey('tool-form-mode'),
        style: TextButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          minimumSize: const Size(0, 30),
          visualDensity: VisualDensity.compact,
        ),
        onPressed: () => controller.setRaw(!controller.raw),
        child: Text(
          controller.raw ? '返回表单' : '高级：以 JSON 填写',
          style: Ty.small.copyWith(fontSize: 11.5, color: Dk.t2),
        ),
      ),
    );
  }

  List<Widget> _fields() {
    final properties = controller.properties;
    if (properties.isEmpty) {
      return [Text('无参数', style: Ty.small.copyWith(color: Dk.t2))];
    }
    final req = controller.required;

    Widget field(String name, Map<String, dynamic> def) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: ToolFormField(
          name: name,
          type: def['type'] is String ? def['type'] as String : 'string',
          description: def['description'] as String?,
          enumValues: (def['enum'] as List?)?.map((e) => e.toString()).toList(),
          isRequired: req.contains(name),
          controller: controller.controllerFor(name),
          boolValue: controller.boolValues[name],
          onBoolChanged: (v) => controller.setBool(name, v),
          onChanged: () {},
        ),
      );
    }

    Map<String, dynamic> defOf(Object? v) =>
        v is Map ? v.cast<String, dynamic>() : const <String, dynamic>{};

    // Required first and always visible; everything else is tucked away.
    // A tool with a dozen optional knobs reads as a wall of boxes otherwise,
    // and most of them are never touched.
    final required = properties.entries
        .where((e) => req.contains(e.key))
        .map((e) => field(e.key, defOf(e.value)))
        .toList();
    final optional =
        properties.entries.where((e) => !req.contains(e.key)).toList();
    if (optional.isEmpty) return required;
    return [
      ...required,
      const SizedBox(height: 2),
      ToolOptionalSection(
        count: optional.length,
        expanded: controller.showOptional,
        onToggle: controller.toggleOptional,
        child: Column(
          children: optional.map((e) => field(e.key, defOf(e.value))).toList(),
        ),
      ),
    ];
  }
}

// ═══════════════════════════════════════════════════════════════
//  Form Field — renders the right input widget per schema type
// ═══════════════════════════════════════════════════════════════

/// Holds a tool's optional parameters out of the way.
///
/// A disclosure rather than a second expansion level of the card — the
/// required fields stay put above it.
/// Optional parameters, tucked behind a disclosure.
class ToolOptionalSection extends StatelessWidget {
  const ToolOptionalSection({
    super.key,
    required this.count,
    required this.expanded,
    required this.onToggle,
    required this.child,
  });

  final int count;
  final bool expanded;
  final VoidCallback onToggle;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        InkWell(
          onTap: onToggle,
          borderRadius: BorderRadius.circular(Rd.sm),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Row(
              children: [
                Icon(
                  expanded ? Icons.expand_less : Icons.expand_more,
                  size: 16,
                  color: Dk.t2,
                ),
                const SizedBox(width: 4),
                Text(
                  '可选参数（$count）',
                  style: Ty.small.copyWith(
                    fontSize: 11.5,
                    color: Dk.t2,
                  ),
                ),
              ],
            ),
          ),
        ),
        if (expanded) ...[
          const SizedBox(height: 4),
          child,
        ],
      ],
    );
  }
}

class ToolFormField extends StatelessWidget {
  const ToolFormField({
    super.key,
    required this.name,
    required this.type,
    required this.description,
    required this.enumValues,
    required this.isRequired,
    required this.controller,
    required this.boolValue,
    required this.onBoolChanged,
    required this.onChanged,
  });

  final String name;
  final String type;
  final String? description;
  final List<String>? enumValues;
  final bool isRequired;
  final TextEditingController controller;
  final bool? boolValue;
  final ValueChanged<bool> onBoolChanged;

  /// Notified on every keystroke — lets the parent re-evaluate the
  /// Execute button's enabled state (`_canExecute` depends on the
  /// controller's text, which does not trigger rebuilds by itself).
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) {
    final translated = parameterLabel(name);
    final showsOriginal = translated != name;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Label row. The translated name leads; the schema name stays
        // alongside it, since that is what the agent's own docs call it.
        Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            Flexible(
              child: Text(
                translated,
                style: Ty.small.copyWith(
                  fontWeight: FontWeight.w600,
                  color: Dk.t1,
                ),
              ),
            ),
            if (showsOriginal) ...[
              const SizedBox(width: 6),
              Text(
                name,
                style: Ty.small.copyWith(
                  fontFamily: 'GeistMono',
                  fontSize: 10,
                  color: Dk.t2,
                ),
              ),
            ],
            const SizedBox(width: 6),
            if (isRequired)
              Text(
                '必填',
                style: Ty.small.copyWith(
                  fontSize: 10,
                  color: Dk.danger,
                ),
              ),
          ],
        ),
        // The description is the agent's own wording, in English more
        // often than not. Shown quietly — it is a hint, not the label.
        if (description != null) ...[
          const SizedBox(height: 2),
          Text(description!,
              style: Ty.small.copyWith(
                color: Dk.t2,
                fontSize: 11,
                height: 1.4,
              )),
        ],
        const SizedBox(height: 5),
        _buildInput(),
      ],
    );
  }

  Widget _buildInput() {
    // A fixed set of choices is a menu, not a box to type into.
    if (enumValues != null && enumValues!.isNotEmpty) {
      return DropdownButtonFormField<String>(
        initialValue:
            enumValues!.contains(controller.text) && controller.text.isNotEmpty
                ? controller.text
                : null,
        isDense: true,
        isExpanded: true,
        decoration: InputDecoration(
          isDense: true,
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          border:
              OutlineInputBorder(borderRadius: BorderRadius.circular(Rd.sm)),
          hintText: '选择',
        ),
        style: Ty.small,
        items: enumValues!
            .map((v) => DropdownMenuItem(value: v, child: Text(v)))
            .toList(),
        onChanged: (v) {
          controller.text = v ?? '';
          onChanged();
        },
      );
    }

    switch (type) {
      case 'boolean':
        // A bare switch loses its question once you flip it, so the row
        // keeps the choice visible on both sides.
        return Row(
          children: [
            Switch(
              value: boolValue ?? false,
              onChanged: onBoolChanged,
            ),
            const SizedBox(width: 8),
            Text(
              boolValue == true ? '是' : '否',
              style: Ty.small.copyWith(
                color: Dk.t2,
              ),
            ),
          ],
        );
      case 'integer':
      case 'number':
        return TextField(
          controller: controller,
          keyboardType: TextInputType.number,
          decoration: InputDecoration(
            isDense: true,
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            border:
                OutlineInputBorder(borderRadius: BorderRadius.circular(Rd.sm)),
            hintText: '0',
          ),
          style: Ty.small,
          onChanged: (_) => onChanged(),
        );
      case 'array':
        return TextField(
          controller: controller,
          decoration: InputDecoration(
            isDense: true,
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            border:
                OutlineInputBorder(borderRadius: BorderRadius.circular(Rd.sm)),
            hintText: '用逗号分隔',
          ),
          style: Ty.small,
          onChanged: (_) => onChanged(),
        );
      default: // string
        return TextField(
          controller: controller,
          decoration: InputDecoration(
            isDense: true,
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            border:
                OutlineInputBorder(borderRadius: BorderRadius.circular(Rd.sm)),
          ),
          style: Ty.small,
          onChanged: (_) => onChanged(),
        );
    }
  }
}

// ═══════════════════════════════════════════════════════════════
//  Type Badge & Status Dot
// ═══════════════════════════════════════════════════════════════

class ToolStatusDot extends StatelessWidget {
  const ToolStatusDot({super.key, required this.status});
  final String status;

  @override
  Widget build(BuildContext context) {
    final color = switch (status) {
      'success' => Dk.ok,
      'error' => Dk.danger,
      'timeout' => Dk.warn,
      'pending' => Dk.blue,
      _ => Dk.t3,
    };
    final icon = switch (status) {
      'success' => Icons.check_circle,
      'error' => Icons.error,
      'timeout' => Icons.timer_off,
      'pending' => Icons.hourglass_top,
      _ => Icons.circle_outlined,
    };
    return Icon(icon, size: 14, color: color);
  }
}

// ═══════════════════════════════════════════════════════════════
//  Result View
// ═══════════════════════════════════════════════════════════════

class ToolResultView extends StatelessWidget {
  const ToolResultView({super.key, required this.state});
  final ToolInvocationState state;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: Dk.codeFloor,
        borderRadius: BorderRadius.circular(Rd.sm),
        border: Border.all(color: Dk.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              ToolStatusDot(status: state.status),
              const SizedBox(width: 6),
              Text('结果 · ${statusLabel(state.status)}',
                  style: Ty.small
                      .copyWith(fontSize: 11.5, fontWeight: FontWeight.w600)),
            ],
          ),
          if (state.error != null) ...[
            const SizedBox(height: 4),
            Text(state.error!, style: Ty.small.copyWith(color: Dk.danger)),
          ],
          if (state.output != null) ...[
            const SizedBox(height: 4),
            SelectableText(
              _formatOutput(state.output),
              style: Ty.small.copyWith(
                  fontFamily: 'GeistMono',
                  fontFamilyFallback: const ['NotoSansSC'],
                  fontSize: 11),
              maxLines: 8,
            ),
          ],
        ],
      ),
    );
  }

  String _formatOutput(dynamic output) {
    if (output is String) return output;
    try {
      return const JsonEncoder.withIndent('  ').convert(output);
    } catch (_) {
      return output.toString();
    }
  }
}

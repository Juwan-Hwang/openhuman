/// What a group tool call looks like on the wire.
library;

import 'dart:convert';

/// The `tool.invoke` a room message carries (the server posts the owner's
/// call into the room as this JSON), or null.
({String invocationId, String toolId, dynamic input})? roomToolCallOf(
    String text) {
  final t = text.trim();
  if (!t.startsWith('{') || !t.contains('tool.invoke')) return null;
  try {
    final j = jsonDecode(t);
    if (j is! Map || j['type'] != 'tool.invoke') return null;
    final id = j['invocation_id'];
    final tool = j['tool_id'];
    if (id is! String || tool is! String) return null;
    return (invocationId: id, toolId: tool, input: j['input']);
  } on FormatException {
    return null;
  }
}

/// A room message's text as a row preview: a tool call reads as one.
String roomPreview(String text) {
  final call = roomToolCallOf(text);
  return call == null ? text : '[调用工具] ${call.toolId}';
}

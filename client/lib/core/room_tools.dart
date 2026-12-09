/// What a group tool call looks like on the wire.
library;

import 'dart:convert';

import 'package:openhuman_sdk_dart/openhuman.dart' as oh;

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
///
/// Files (attached, or named by `[文件] …` lines) read as `[文件] 名称`
/// after the words, never as a raw download link.
String roomPreview(String text, {List<oh.FileAttachment> files = const []}) {
  final call = roomToolCallOf(text);
  if (call != null) return '[调用工具] ${call.toolId}';
  final (words, lined) = oh.parseFileLines(text);
  final all = [
    ...files,
    for (final f in lined)
      if (!files.any((x) => x.fileId == f.fileId)) f,
  ];
  if (all.isEmpty) return text;
  final tag = all.length == 1
      ? '[文件] ${all.first.filename}'
      : '[文件] ${all.first.filename} 等 ${all.length} 个';
  return words.isEmpty ? tag : '$words $tag';
}

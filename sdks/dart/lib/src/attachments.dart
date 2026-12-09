/// Files posted into a conversation, and room notices.
///
/// A room message or a 1:1 reply can carry files that were first uploaded
/// to `/v1/files`. The server describes each one the same way everywhere:
///
/// * `message.received` → `data.attachments`
/// * `GET /v1/rooms/:id/messages` → `metadata.attachments`
/// * `GET /v1/conversations/:id/messages` → `attachments`
///
/// ```json
/// {"file_id": "file-…", "filename": "notes.txt", "mime_type": "text/plain",
///  "size_bytes": 11, "download_path": "/v1/files/file-…/content",
///  "caller_download_url": "https://…/v1/files/file-…/content"}
/// ```
///
/// A member downloads one with their own key through `download_path`
/// ([OpenHumanClient.fileContent] with [FileAttachment.fileId]).
///
/// In a 1:1 the stored reply text also carries one readable line per
/// file, `[文件] 名称 (大小) 下载: <url>` — what the other side's tool
/// reads. [parseFileLines] turns those lines back into attachments.
library;

/// One file attached to a message.
class FileAttachment {
  const FileAttachment({
    required this.fileId,
    required this.filename,
    this.mimeType,
    this.sizeBytes = 0,
    this.downloadPath,
    this.callerDownloadUrl,
  });

  factory FileAttachment.fromJson(Map<String, dynamic> j) {
    final id = (j['file_id'] ?? j['id']) as String? ?? '';
    return FileAttachment(
      fileId: id,
      filename: j['filename'] as String? ?? id,
      mimeType: (j['mime_type'] ?? j['mime']) as String?,
      sizeBytes: (j['size_bytes'] as num?)?.toInt() ?? 0,
      downloadPath: j['download_path'] as String? ??
          (id.isEmpty ? null : '/v1/files/$id/content'),
      callerDownloadUrl: j['caller_download_url'] as String?,
    );
  }

  final String fileId;
  final String filename;
  final String? mimeType;
  final int sizeBytes;

  /// `/v1/files/<id>/content`, read with the member's own key.
  final String? downloadPath;

  /// The link the other side's tool reads.
  final String? callerDownloadUrl;

  Map<String, dynamic> toJson() => {
        'file_id': fileId,
        'filename': filename,
        if (mimeType != null) 'mime_type': mimeType,
        'size_bytes': sizeBytes,
        if (downloadPath != null) 'download_path': downloadPath,
        if (callerDownloadUrl != null) 'caller_download_url': callerDownloadUrl,
      };

  @override
  bool operator ==(Object other) =>
      other is FileAttachment &&
      other.fileId == fileId &&
      other.filename == filename &&
      other.mimeType == mimeType &&
      other.sizeBytes == sizeBytes;

  @override
  int get hashCode => Object.hash(fileId, filename, mimeType, sizeBytes);
}

/// The attachments a message payload carries, wherever the server put
/// them (`attachments`, or `metadata.attachments`). Empty when none.
List<FileAttachment> attachmentsIn(Map<String, dynamic>? data) {
  if (data == null) return const [];
  Object? raw = data['attachments'];
  if (raw is! List) {
    final meta = data['metadata'];
    if (meta is Map) raw = meta['attachments'];
  }
  if (raw is! List) return const [];
  return [
    for (final a in raw)
      if (a is Map<String, dynamic>) FileAttachment.fromJson(a),
  ].where((a) => a.fileId.isNotEmpty).toList();
}

/// A stored file id inside a link or text.
final RegExp fileIdPattern = RegExp(r'file-[0-9a-zA-Z]{8,}');

/// One `[文件] 名称 (大小) 下载: <url>` line.
final RegExp _fileLine =
    RegExp(r'^\s*\[文件\]\s+(.+)\s+\(([^()]*)\)\s+下载:\s*(\S*)\s*$');

/// Split a message's text into its words and the files its
/// `[文件] 名称 (大小) 下载: <url>` lines name. A line whose link carries
/// no file id stays in the words.
(String, List<FileAttachment>) parseFileLines(String text) {
  if (!text.contains('[文件]')) return (text, const []);
  final keep = <String>[];
  final files = <FileAttachment>[];
  for (final line in text.split('\n')) {
    final m = _fileLine.firstMatch(line);
    final id = m == null ? null : fileIdPattern.firstMatch(m.group(3)!)?.group(0);
    if (m == null || id == null) {
      keep.add(line);
      continue;
    }
    final url = m.group(3)!;
    files.add(FileAttachment(
      fileId: id,
      filename: m.group(1)!.trim(),
      sizeBytes: parseHumanSize(m.group(2)!),
      downloadPath: '/v1/files/$id/content',
      callerDownloadUrl: url.isEmpty ? null : url,
    ));
  }
  return (keep.join('\n').trim(), files);
}

/// `"816.2 KB"` → bytes (approximately; the line rounds). 0 when unreadable.
int parseHumanSize(String s) {
  final m = RegExp(r'^\s*([0-9]+(?:\.[0-9]+)?)\s*(B|KB|MB|GB)\s*$',
          caseSensitive: false)
      .firstMatch(s);
  if (m == null) return 0;
  final v = double.tryParse(m.group(1)!) ?? 0;
  final mult = switch (m.group(2)!.toUpperCase()) {
    'KB' => 1024,
    'MB' => 1024 * 1024,
    'GB' => 1024 * 1024 * 1024,
    _ => 1,
  };
  return (v * mult).round();
}

/// `room.dissolved`: the owner dissolved a room I was in. Sent live, or
/// replayed on my next connect when I was offline ([replayed]).
class RoomDissolved {
  const RoomDissolved({
    required this.roomId,
    required this.roomTitle,
    this.byId,
    this.byName,
    this.dissolvedAt,
    required this.notice,
    this.replayed = false,
  });

  /// From the event's `data` (and its `conversation_id` as a fallback
  /// for the room id).
  factory RoomDissolved.fromJson(
    Map<String, dynamic> data, {
    String? conversationId,
  }) {
    final id = data['room_id'] as String? ?? conversationId ?? '';
    final title = data['room_title'] as String? ?? id;
    final notice = data['notice'] as String?;
    return RoomDissolved(
      roomId: id,
      roomTitle: title,
      byId: data['by_id'] as String?,
      byName: data['by_name'] as String?,
      dissolvedAt: DateTime.tryParse(data['dissolved_at'] as String? ?? ''),
      notice: notice == null || notice.isEmpty ? '群主已解散群聊「$title」' : notice,
      replayed: data['replayed'] == true,
    );
  }

  final String roomId;
  final String roomTitle;
  final String? byId;
  final String? byName;
  final DateTime? dissolvedAt;

  /// What to tell the person, e.g. `群主已解散群聊「work」`.
  final String notice;

  /// Told on reconnect: it happened while I had no device online.
  final bool replayed;
}

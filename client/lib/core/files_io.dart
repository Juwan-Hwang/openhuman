/// Getting files in and out: picking attachments for an answer, reading
/// the bytes behind an attachment (inline `data:` URL or a link), saving
/// them, and opening them with the system's own app.
library;

import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:http/http.dart' as http;

import 'platform/files_platform.dart' as plat;
import 'platform/open_outcome.dart';

export 'platform/open_outcome.dart';

import 'tasks.dart';

/// Test seam: swap the platform pieces out.
class FilesIo {
  static Future<List<OutgoingFile>> Function(List<String> extensions) pick =
      _pick;
  static Future<String?> Function(String name, Uint8List bytes) save = _save;
  static Future<OpenOutcome> Function(String name, Uint8List bytes,
      {String? mime}) open = _open;

  /// Reads a file stored on the server (`/v1/files/<id>/content`) with
  /// my own key. Set by the chat once the client exists; null before.
  static Future<Uint8List> Function(String fileId)? fetchStored;

  /// Stored files already read, so a picture is fetched once.
  static final Map<String, Uint8List> _stored = {};
  static final Map<String, Future<Uint8List?>> _storedPending = {};

  /// The bytes of stored file [fileId] (cached), or null when it cannot be
  /// read (no client yet, gone, not mine to read).
  static Future<Uint8List?> stored(String fileId) {
    final hit = _stored[fileId];
    if (hit != null) return Future.value(hit);
    final fetch = fetchStored;
    if (fetch == null) return Future.value(null);
    return _storedPending[fileId] ??= () async {
      try {
        final b = await fetch(fileId);
        _stored[fileId] = b;
        return b;
      } catch (_) {
        return null;
      } finally {
        _storedPending.remove(fileId);
      }
    }();
  }

  /// Forget cached stored files (tests).
  static void clearStored() {
    _stored.clear();
    _storedPending.clear();
  }

  static Future<List<OutgoingFile>> _pick(List<String> extensions) async {
    final groups = extensions.isEmpty
        ? const <XTypeGroup>[]
        : [typeGroupFor(extensions)];
    final picked = await openFiles(acceptedTypeGroups: groups);
    final out = <OutgoingFile>[];
    for (final f in picked) {
      out.add(
        OutgoingFile(
          name: f.name,
          bytes: await f.readAsBytes(),
          mime: mimeForName(f.name),
        ),
      );
    }
    return out;
  }

  static Future<String?> _save(String name, Uint8List bytes) =>
      plat.saveBytes(name, bytes, mimeForName(name));

  static Future<OpenOutcome> _open(String name, Uint8List bytes,
          {String? mime}) =>
      plat.openBytes(name, bytes, mime ?? mimeForName(name));
}

/// One picker filter for [extensions] that every platform accepts:
/// extensions (desktop, web), mime types (Android) and UTIs (iOS, which
/// refuses a group with extensions alone).
XTypeGroup typeGroupFor(List<String> extensions) {
  final mimes = <String>{};
  final utis = <String>{};
  for (final e in extensions) {
    final m = mimeForName('x.$e');
    if (m != 'application/octet-stream') mimes.add(m);
    utis.add(switch (m.split('/').first) {
      'image' => 'public.image',
      'audio' => 'public.audio',
      'video' => 'public.movie',
      'text' => 'public.text',
      _ => 'public.data',
    });
  }
  return XTypeGroup(
    label: '支持的文件',
    extensions: extensions,
    mimeTypes: mimes.toList(),
    uniformTypeIdentifiers: utis.toList(),
  );
}

/// The scheme of an attachment that lives on the server as a stored file:
/// `ohfile:<file-id>`, read through `/v1/files/<id>/content` with my key.
const String kStoredFileScheme = 'ohfile:';

/// The attachment URI for stored file [fileId].
String storedFileUri(String fileId) => '$kStoredFileScheme$fileId';

/// The stored file id behind [uri], or null when it is not one.
String? storedFileIdOf(String uri) => uri.startsWith(kStoredFileScheme)
    ? uri.substring(kStoredFileScheme.length)
    : null;

/// The bytes behind an attachment URI.
Future<Uint8List?> bytesOf(String uri) async {
  final stored = storedFileIdOf(uri);
  if (stored != null) return FilesIo.stored(stored);
  final d = decodeDataUrl(uri);
  if (d != null) return Uint8List.fromList(d.$2);
  if (!uri.startsWith('http://') && !uri.startsWith('https://')) return null;
  try {
    final res = await http.get(Uri.parse(uri));
    return res.statusCode == 200 ? res.bodyBytes : null;
  } catch (_) {
    return null;
  }
}

/// "1.2 MB", "340 KB".
String sizeLabel(int bytes) {
  if (bytes <= 0) return '';
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).round()} KB';
  final mb = bytes / (1024 * 1024);
  return '${mb < 10 ? mb.toStringAsFixed(1) : mb.round()} MB';
}

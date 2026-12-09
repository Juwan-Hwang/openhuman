/// Uploads to the file library, kept outside the sheet so they live on
/// when it closes: each picked file shows as a row at once (上传中…, with
/// how far it got), becomes the stored file the moment the server takes
/// it, or stays as 上传失败 with a retry. The same file (name and size) is
/// never sent twice while one copy is still on its way.
library;

import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:openhuman_sdk_dart/openhuman.dart' as oh;

import '../../core/plain_error.dart';
import '../../core/sdk_provider.dart';
import '../../core/tasks.dart';
import 'file_library.dart' show fileLibraryProvider;

/// One file on its way up, or one that did not make it.
class FileUpload {
  const FileUpload({
    required this.key,
    required this.name,
    required this.bytes,
    this.mime,
    this.progress = 0,
    this.error,
  });

  /// Name and size: what makes two picks "the same file".
  final String key;
  final String name;
  final Uint8List bytes;
  final String? mime;

  /// 0..1, how much of it went out.
  final double progress;

  /// Why it failed; null while it is still going.
  final String? error;

  int get size => bytes.length;
  bool get failed => error != null;

  FileUpload copyWith({double? progress, String? error, bool clearError = false}) =>
      FileUpload(
        key: key,
        name: name,
        bytes: bytes,
        mime: mime,
        progress: progress ?? this.progress,
        error: clearError ? null : (error ?? this.error),
      );
}

class FileUploadsState {
  const FileUploadsState({this.pending = const [], this.added = const []});

  /// Newest first.
  final List<FileUpload> pending;

  /// Stored files the server just confirmed, newest first, shown until
  /// the library's own list has them.
  final List<oh.StoredFileInfo> added;
}

/// The key two picks share when they are the same file.
String uploadKey(String name, int size) => '$name\u0000$size';

class FileUploads extends StateNotifier<FileUploadsState> {
  FileUploads(this._ref) : super(const FileUploadsState());

  final Ref _ref;

  /// Start uploading [files]. Returns the names skipped because the
  /// same file is already on its way.
  List<String> start(List<OutgoingFile> files) {
    final skipped = <String>[];
    final fresh = <FileUpload>[];
    for (final f in files) {
      final key = uploadKey(f.name, f.bytes.length);
      final existing = state.pending.where((u) => u.key == key).firstOrNull;
      if (existing != null && !existing.failed) {
        skipped.add(f.name);
        continue;
      }
      if (fresh.any((u) => u.key == key)) {
        skipped.add(f.name);
        continue;
      }
      fresh.add(FileUpload(key: key, name: f.name, bytes: f.bytes, mime: f.mime));
    }
    if (fresh.isEmpty) return skipped;
    final keys = {for (final u in fresh) u.key};
    state = FileUploadsState(
      // A failed copy of the same file gives way to the new attempt.
      pending: [
        ...fresh.reversed,
        ...state.pending.where((u) => !keys.contains(u.key)),
      ],
      added: state.added,
    );
    for (final u in fresh) {
      _run(u);
    }
    return skipped;
  }

  /// Send a failed one again.
  void retry(String key) {
    final u = state.pending.where((u) => u.key == key).firstOrNull;
    if (u == null || !u.failed) return;
    _update(key, (u) => u.copyWith(progress: 0, clearError: true));
    _run(u);
  }

  /// Drop a failed one.
  void dismiss(String key) {
    state = FileUploadsState(
      pending: state.pending.where((u) => u.key != key || !u.failed).toList(),
      added: state.added,
    );
  }

  /// The library list caught up (or they were deleted): stop holding them.
  void forget(Iterable<String> ids) {
    final gone = ids.toSet();
    if (!state.added.any((f) => gone.contains(f.id))) return;
    state = FileUploadsState(
      pending: state.pending,
      added: state.added.where((f) => !gone.contains(f.id)).toList(),
    );
  }

  void _update(String key, FileUpload Function(FileUpload) f) {
    state = FileUploadsState(
      pending: [
        for (final u in state.pending) u.key == key ? f(u) : u,
      ],
      added: state.added,
    );
  }

  Future<void> _run(FileUpload u) async {
    var shown = -1;
    try {
      final stored = await _ref.read(openHumanClientProvider).uploadFile(
        u.name,
        u.bytes,
        mime: u.mime,
        onProgress: (sent, total) {
          if (!mounted || total <= 0) return;
          final pct = (sent * 100 / total).floor();
          if (pct == shown) return;
          shown = pct;
          _update(u.key, (x) => x.copyWith(progress: pct / 100));
        },
      );
      if (!mounted) return;
      state = FileUploadsState(
        pending: state.pending.where((x) => x.key != u.key).toList(),
        added: [stored, ...state.added.where((f) => f.id != stored.id)],
      );
      // The library refetches now, not on some later event.
      _ref.invalidate(fileLibraryProvider);
    } catch (e) {
      if (!mounted) return;
      _update(u.key, (x) => x.copyWith(error: plainError(e)));
    }
  }
}

final fileUploadsProvider =
    StateNotifierProvider<FileUploads, FileUploadsState>((ref) {
  return FileUploads(ref);
});

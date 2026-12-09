/// 文件库: every file this account holds on the server — what was sent to
/// you, and what you answered with — to open, save, or remove.
library;

import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:openhuman_sdk_dart/openhuman.dart' as oh;

import '../../app/adaptive.dart';
import '../../app/theme.dart';
import '../../core/plain_error.dart';
import '../../core/files_io.dart';
import '../../core/sdk_provider.dart';
import '../../core/tasks.dart';
import '../../widgets/controls.dart';
import '../../widgets/glyphs.dart';
import '../../widgets/haptics.dart';
import '../../widgets/sheet.dart';
import '../../widgets/swipe_actions.dart';
import '../chat/conversation_sidebar.dart' show rowTime;
import 'file_uploads.dart';
import '../chat/stream/message_stream.dart' show beijing;

/// The library, newest first. Refreshed by invalidating it.
final fileLibraryProvider =
    FutureProvider.autoDispose<List<oh.StoredFileInfo>>((ref) async {
  final files = await ref.read(openHumanClientProvider).listFiles();
  files.sort((a, b) {
    final x = a.createdAt, y = b.createdAt;
    if (x == null || y == null) return 0;
    return y.compareTo(x);
  });
  return files;
});

class FileLibrarySheet extends ConsumerStatefulWidget {
  const FileLibrarySheet({super.key});

  static Future<void> show(BuildContext context) => showDkSheet<void>(
        context,
        maxWidth: 680,
        builder: (_) => const FileLibrarySheet(),
      );

  @override
  ConsumerState<FileLibrarySheet> createState() => _FileLibrarySheetState();
}

class _FileLibrarySheetState extends ConsumerState<FileLibrarySheet> {
  /// Files with an action in flight, so their row shows it.
  final _busy = <String>{};
  /// The picker is open (a second tap does not open another).
  bool _choosing = false;
  final _swipe = SwipeGroup();

  /// Picked files in selection mode; `null` when not selecting.
  Set<String>? _picked;

  @override
  void dispose() {
    _swipe.dispose();
    super.dispose();
  }

  void _toggle(String id) {
    Haptic.tick();
    setState(() {
      final p = {...?_picked};
      p.contains(id) ? p.remove(id) : p.add(id);
      _picked = p;
    });
  }

  Future<void> _deleteMany(Set<String> ids) async {
    if (ids.isEmpty) return;
    final yes = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(ids.length == 1 ? '删除文件' : '删除 ${ids.length} 个文件'),
        content: const Text('此操作无法撤销。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(c).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const ValueKey('files-delete-confirm'),
            style: FilledButton.styleFrom(backgroundColor: Dk.danger),
            onPressed: () => Navigator.of(c).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (yes != true || !mounted) return;
    setState(() => _busy.addAll(ids));
    final client = ref.read(openHumanClientProvider);
    final results = await Future.wait(
      ids.map((id) => client.deleteFile(id).catchError((_) => false)),
    );
    if (!mounted) return;
    final n = results.where((ok) => ok).length;
    setState(() {
      _busy.removeAll(ids);
      _picked = null;
    });
    ref.read(fileUploadsProvider.notifier).forget(ids);
    ref.invalidate(fileLibraryProvider);
    Haptic.tick();
    toast(context, n == ids.length ? '已删除 $n 个文件' : '已删除 $n 个，其余无法删除');
  }

  Future<void> _withRow(String id, Future<void> Function() action) async {
    if (_busy.contains(id)) return;
    setState(() => _busy.add(id));
    try {
      await action();
    } catch (e) {
      if (mounted) toast(context, '出错了：${plainError(e)}');
    } finally {
      if (mounted) setState(() => _busy.remove(id));
    }
  }

  /// The file's bytes, or null after saying the download failed.
  Future<Uint8List?> _download(oh.StoredFileInfo f) async {
    try {
      return await ref.read(openHumanClientProvider).fileContent(f.id);
    } catch (e) {
      if (mounted) toast(context, '下载失败：${plainError(e)}');
      return null;
    }
  }

  Future<void> _saveBytes(oh.StoredFileInfo f, Uint8List bytes) async {
    try {
      final where = await FilesIo.save(f.filename, bytes);
      if (where != null && mounted) toast(context, '已保存');
    } catch (e) {
      if (mounted) toast(context, '无法保存：${plainError(e)}');
    }
  }

  Future<void> _save(oh.StoredFileInfo f) => _withRow(f.id, () async {
        final bytes = await _download(f);
        if (bytes != null) await _saveBytes(f, bytes);
      });

  Future<void> _open(oh.StoredFileInfo f) => _withRow(f.id, () async {
        final bytes = await _download(f);
        if (bytes == null) return;
        OpenOutcome out;
        try {
          out = await FilesIo.open(
            f.filename,
            bytes,
            mime: f.mime ?? mimeForName(f.filename),
          );
        } catch (_) {
          out = OpenOutcome.failed;
        }
        if (out == OpenOutcome.opened || !mounted) return;
        // It downloaded fine; only opening it failed. Saving still works.
        toast(
          context,
          out == OpenOutcome.noApp ? '没有能打开这种文件的应用' : '无法打开此文件',
          action: '保存',
          onAction: () => _saveBytes(f, bytes),
        );
      });

  Future<void> _delete(oh.StoredFileInfo f) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('删除文件'),
        content: const Text('此操作无法撤销。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(c).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(c).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (yes != true) return;
    await _withRow(f.id, () async {
      final ok = await ref.read(openHumanClientProvider).deleteFile(f.id);
      if (!ok) throw StateError('refused');
      ref.read(fileUploadsProvider.notifier).forget([f.id]);
      ref.invalidate(fileLibraryProvider);
      if (mounted) toast(context, '已删除');
    });
  }

  /// Pick files and start uploading them. Each one shows as a row at
  /// once; the same file already on its way is not sent again.
  Future<void> _upload() async {
    if (_choosing) return;
    _choosing = true;
    try {
      final picked = await FilesIo.pick(const []);
      if (!mounted || picked.isEmpty) return;
      final skipped = ref.read(fileUploadsProvider.notifier).start(picked);
      if (skipped.isNotEmpty && mounted) {
        toast(
          context,
          skipped.length == 1
              ? '“${skipped.first}”正在上传，无需重复上传'
              : '${skipped.length} 个文件正在上传，无需重复上传',
        );
      }
    } catch (e) {
      if (mounted) toast(context, '无法选择文件：${plainError(e)}');
    } finally {
      _choosing = false;
    }
  }

  /// Files on their way up first, then the library, newest first.
  Widget _listOf(List<oh.StoredFileInfo> list, List<FileUpload> pending) {
    return ListView.separated(
      shrinkWrap: true,
      padding:
          const EdgeInsets.fromLTRB(Sp.x4, 0, Sp.x4, Sp.x5),
      itemCount: pending.length + list.length,
      separatorBuilder: (_, __) => const SizedBox(height: 2),
      itemBuilder: (_, i) {
        if (i < pending.length) {
          final u = pending[i];
          return _UploadRow(
            key: ValueKey('upload-${u.key}'),
            upload: u,
            onRetry: () =>
                ref.read(fileUploadsProvider.notifier).retry(u.key),
            onDismiss: () =>
                ref.read(fileUploadsProvider.notifier).dismiss(u.key),
          );
        }
        final f = list[i - pending.length];
        final picking = _picked != null;
        return SwipeRow(
          key: ValueKey('file-${f.id}'),
          id: f.id,
          group: _swipe,
          enabled: Touch.primary && !picking,
          actions: [
            SwipeAction(
              label: '删除',
              icon: Icons.delete_outline_rounded,
              color: Dk.danger,
              foreground: Dk.ink,
              onTap: () => _deleteMany({f.id}),
            ),
          ],
          child: _FileRow(
            key: ValueKey('file-row-${f.id}'),
            file: f,
            busy: _busy.contains(f.id),
            picking: picking,
            picked: _picked?.contains(f.id) ?? false,
            onOpen:
                picking ? () => _toggle(f.id) : () => _open(f),
            onLongPress: picking
                ? null
                : () {
                    Haptic.menu();
                    setState(() => _picked = {f.id});
                  },
            onSave: () => _save(f),
            onDelete: () => _delete(f),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final files = ref.watch(fileLibraryProvider);
    final uploads = ref.watch(fileUploadsProvider);
    // Once the library's own list has a just-uploaded file, stop holding
    // a copy of it.
    ref.listen(fileLibraryProvider, (_, next) {
      final got = next.valueOrNull;
      if (got == null) return;
      final ids = {for (final f in got) f.id};
      ref
          .read(fileUploadsProvider.notifier)
          .forget(uploads.added.map((f) => f.id).where(ids.contains));
    });
    final list = mergeUploaded(files.valueOrNull, uploads.added);
    final total = list.fold<int>(0, (s, f) => s + f.bytes);

    return PopScope(
      // Back leaves selection first, then closes the sheet.
      canPop: _picked == null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) setState(() => _picked = null);
      },
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(Sp.x6, Sp.x2, Sp.x3, Sp.x4),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('文件', style: Ty.title.copyWith(fontSize: 18)),
                      const SizedBox(height: 4),
                      Text(
                        files.hasValue && list.isNotEmpty
                            ? '${list.length} 个文件 · ${sizeLabel(total)}'
                            : '',
                        style: Ty.small,
                      ),
                    ],
                  ),
                ),
                if (_picked != null) ...[
                  TextButton(
                    key: const ValueKey('files-select-all'),
                    onPressed: () => setState(() {
                      final all = list.every((f) => _picked!.contains(f.id));
                      _picked = all ? {} : {for (final f in list) f.id};
                    }),
                    child: Text(
                      list.isNotEmpty &&
                              list.every((f) => _picked!.contains(f.id))
                          ? '取消全选'
                          : '全选',
                    ),
                  ),
                  TextButton(
                    key: const ValueKey('files-delete-picked'),
                    style: TextButton.styleFrom(foregroundColor: Dk.danger),
                    onPressed: _picked!.isEmpty
                        ? null
                        : () => _deleteMany({..._picked!}),
                    child: Text(
                      _picked!.isEmpty ? '删除' : '删除 (${_picked!.length})',
                    ),
                  ),
                  TextButton(
                    key: const ValueKey('files-select-done'),
                    onPressed: () => setState(() => _picked = null),
                    child: const Text('完成'),
                  ),
                ] else ...[
                  if (list.isNotEmpty)
                    TextButton(
                      key: const ValueKey('files-select'),
                      onPressed: () => setState(() => _picked = {}),
                      child: const Text('选择'),
                    ),
                  DkButton(
                    key: const ValueKey('files-upload'),
                    label: '上传',
                    glyph: Glyph.plus,
                    dense: true,
                    onTap: _upload,
                  ),
                ],
                const SizedBox(width: Sp.x1),
                DkIconButton(
                  glyph: Glyph.close,
                  label: '关闭',
                  onTap: () => Navigator.of(context).pop(),
                ),
              ],
            ),
          ),
          Flexible(
            child: (uploads.pending.isNotEmpty || uploads.added.isNotEmpty)
                ? _listOf(list, uploads.pending)
                : files.when(
              loading: () => const _Note(loading: true, title: '正在加载…'),
              error: (e, __) => _Note(
                icon: Icons.cloud_off_outlined,
                title: '无法加载文件',
                subtitle: plainError(e),
                action: DkButton(
                  label: '重试',
                  glyph: Glyph.retry,
                  dense: true,
                  onTap: () => ref.invalidate(fileLibraryProvider),
                ),
              ),
              data: (_) => list.isEmpty
                  ? const _Note(
                      icon: Icons.folder_open_outlined,
                      title: '没有文件',
                    )
                  : _listOf(list, const []),
            ),
          ),
        ],
      ),
    );
  }
}

/// The library as fetched, with files the server just took that the
/// fetched list does not have yet on top.
List<oh.StoredFileInfo> mergeUploaded(
  List<oh.StoredFileInfo>? fetched,
  List<oh.StoredFileInfo> added,
) {
  final have = {for (final f in fetched ?? const <oh.StoredFileInfo>[]) f.id};
  return [
    for (final f in added)
      if (!have.contains(f.id)) f,
    ...?fetched,
  ];
}

/// A file on its way up (上传中…, how far it got) or one that did not
/// make it (上传失败, tap to try again).
class _UploadRow extends StatelessWidget {
  const _UploadRow({
    super.key,
    required this.upload,
    required this.onRetry,
    required this.onDismiss,
  });

  final FileUpload upload;
  final VoidCallback onRetry;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final u = upload;
    final pct = (u.progress * 100).floor();
    final meta = u.failed
        ? '上传失败 · ${u.error}'
        : [
            if (sizeLabel(u.size).isNotEmpty) sizeLabel(u.size),
            pct > 0 && pct < 100 ? '上传中… $pct%' : '上传中…',
          ].join(' · ');
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: u.failed ? onRetry : null,
        borderRadius: BorderRadius.circular(Rd.md),
        splashFactory: NoSplash.splashFactory,
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: Sp.x2,
            vertical: Sp.x25,
          ),
          child: Row(
            children: [
              SizedBox(
                width: 22,
                height: 22,
                child: u.failed
                    ? Icon(Icons.error_outline_rounded,
                        size: 20, color: Dk.danger)
                    : CircularProgressIndicator(
                        strokeWidth: 2,
                        value: pct > 0 && pct < 100 ? u.progress : null,
                        color: Dk.t2,
                      ),
              ),
              const SizedBox(width: Sp.x3),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      u.name,
                      style: Ty.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      meta,
                      style: Ty.small.copyWith(
                        color: u.failed ? Dk.dangerInk : null,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              if (u.failed) ...[
                TextButton(
                  key: const ValueKey('upload-retry'),
                  onPressed: onRetry,
                  child: const Text('重试'),
                ),
                DkIconButton(
                  glyph: Glyph.close,
                  label: '移除',
                  onTap: onDismiss,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Where a file came from, in words.
String fileOrigin(oh.StoredFileInfo f) {
  final p = (f.purpose ?? '').toLowerCase();
  if (p.contains('answer') || p.contains('output') || p.contains('result')) {
    return '已发送';
  }
  if (p == 'user_data' || p.isEmpty) return '已上传';
  if (p.contains('vision') || p.contains('assistants')) return '已接收';
  return p;
}

class _FileRow extends StatefulWidget {
  const _FileRow({
    super.key,
    required this.file,
    required this.busy,
    required this.onOpen,
    required this.onSave,
    required this.onDelete,
    this.picking = false,
    this.picked = false,
    this.onLongPress,
  });

  final oh.StoredFileInfo file;
  final bool busy;
  final bool picking;
  final bool picked;
  final VoidCallback? onLongPress;
  final VoidCallback onOpen;
  final VoidCallback onSave;
  final VoidCallback onDelete;

  @override
  State<_FileRow> createState() => _FileRowState();
}

class _FileRowState extends State<_FileRow> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final f = widget.file;
    final mime = f.mime ?? mimeForName(f.filename);
    final when = f.createdAt == null
        ? null
        : rowTime(
            beijing(f.createdAt!.millisecondsSinceEpoch),
            beijing(DateTime.now().millisecondsSinceEpoch),
          );
    final meta = [
      if (sizeLabel(f.bytes).isNotEmpty) sizeLabel(f.bytes),
      if (when != null) when,
      fileOrigin(f),
    ].join(' · ');
    final showActions =
        !widget.picking && (widget.busy || _hover || Touch.primary);

    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: widget.busy ? null : widget.onOpen,
          onLongPress: widget.onLongPress,
          borderRadius: BorderRadius.circular(Rd.md),
          hoverColor: Dk.p2,
          splashFactory: NoSplash.splashFactory,
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: Sp.x2,
              vertical: Sp.x25,
            ),
            child: Row(
              children: [
                AnimatedContainer(
                  duration: Mo.of(context, Mo.base),
                  curve: Mo.expo,
                  width: widget.picking ? 34 : 0,
                  height: 22,
                  child: ClipRect(
                    child: OverflowBox(
                      alignment: Alignment.centerLeft,
                      minWidth: 0,
                      maxWidth: 34,
                      maxHeight: 22,
                      child: AnimatedContainer(
                        duration: Mo.fast,
                        width: 22,
                        height: 22,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: widget.picked ? Dk.t1 : Colors.transparent,
                          border: Border.all(
                            color: widget.picked ? Dk.t1 : Dk.t3,
                            width: 1.5,
                          ),
                        ),
                        child: widget.picked
                            ? Icon(
                                Icons.check_rounded,
                                size: 15,
                                color: Dk.ink,
                              )
                            : null,
                      ),
                    ),
                  ),
                ),
                _KindBadge(mime: mime, name: f.filename),
                const SizedBox(width: Sp.x3),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        f.filename.isEmpty ? f.id : f.filename,
                        style: Ty.name.copyWith(color: Dk.t1Soft),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 2),
                      Text(
                        meta,
                        style: Ty.small.copyWith(fontSize: 11.5, color: Dk.t3),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: Sp.x2),
                if (widget.busy)
                  SizedBox.square(
                    dimension: Sz.glyphSm,
                    child: CircularProgressIndicator(
                      strokeWidth: Sz.stroke,
                      color: Dk.t2,
                    ),
                  )
                else
                  AnimatedOpacity(
                    duration: Mo.fast,
                    opacity: showActions ? 1 : 0,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        DkIconButton(
                          glyph: Glyph.save,
                          label: '保存',
                          glyphSize: Sz.glyphSm,
                          onTap: showActions ? widget.onSave : null,
                        ),
                        DkIconButton(
                          glyph: Glyph.trash,
                          label: '删除',
                          glyphSize: Sz.glyphSm,
                          onTap: showActions ? widget.onDelete : null,
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A file's kind at a glance: a tinted square with its extension.
class _KindBadge extends StatelessWidget {
  const _KindBadge({required this.mime, required this.name});
  final String mime;
  final String name;

  @override
  Widget build(BuildContext context) {
    final (icon, tint) = switch (mime.split('/').first) {
      'image' => (Icons.image_outlined, Dk.blue),
      'audio' => (Icons.graphic_eq_rounded, Dk.ok),
      'video' => (Icons.movie_outlined, Dk.warn),
      _ => (Icons.description_outlined, Dk.t2),
    };
    return Container(
      width: 36,
      height: 36,
      decoration: BoxDecoration(
        color: tint.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(Rd.md),
        border: Border.all(color: tint.withValues(alpha: 0.22)),
      ),
      child: Icon(icon, size: 18, color: tint),
    );
  }
}

class _Note extends StatelessWidget {
  const _Note({
    required this.title,
    this.icon,
    this.subtitle,
    this.action,
    this.loading = false,
  });

  final String title;
  final IconData? icon;
  final String? subtitle;
  final Widget? action;
  final bool loading;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(Sp.x6, Sp.x8, Sp.x6, Sp.x10),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (loading)
            SizedBox.square(
              dimension: 20,
              child: CircularProgressIndicator(
                strokeWidth: Sz.stroke,
                color: Dk.t2,
              ),
            )
          else if (icon != null)
            Icon(icon, size: 22, color: Dk.t3),
          const SizedBox(height: Sp.x3),
          Text(title, style: Ty.small.copyWith(color: Dk.t2)),
          if (subtitle != null && subtitle!.isNotEmpty) ...[
            const SizedBox(height: Sp.x15),
            Text(
              subtitle!,
              textAlign: TextAlign.center,
              style: Ty.small.copyWith(color: Dk.t3, fontSize: 12),
            ),
          ],
          if (action != null) ...[const SizedBox(height: Sp.x4), action!],
        ],
      ),
    );
  }
}

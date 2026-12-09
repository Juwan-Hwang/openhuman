/// 个人资料: the signed-in person's own name, title and picture.
///
/// Opened from the avatar at the foot of the conversation list and from
/// "我" in a room's member list. A saved change is pushed by the server to
/// every room the person is in, and [People] redraws every avatar and name
/// in this app at once.
library;

import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:openhuman_sdk_dart/openhuman.dart' as oh;

import '../../app/theme.dart';
import '../../core/plain_error.dart';
import '../../core/files_io.dart';
import '../../core/people.dart';
import '../../core/profile.dart';
import '../../core/sdk_provider.dart';
import '../../core/session.dart';
import '../../widgets/avatar.dart';
import '../../widgets/controls.dart';
import '../../widgets/glyphs.dart';
import '../../widgets/haptics.dart';
import '../../widgets/sheet.dart';

class ProfileSheet extends ConsumerStatefulWidget {
  const ProfileSheet({super.key});

  static Future<void> show(BuildContext context) => showDkSheet<void>(
        context,
        maxWidth: 520,
        builder: (_) => const ProfileSheet(),
      );

  @override
  ConsumerState<ProfileSheet> createState() => _ProfileSheetState();
}

class _ProfileSheetState extends ConsumerState<ProfileSheet> {
  final _name = TextEditingController();
  final _title = TextEditingController();
  bool _seeded = false;
  bool _saving = false;
  bool _picturing = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    // Fresh from the server each time the sheet opens.
    ref.read(myProfileProvider.notifier).load();
  }

  Future<void> _signOut() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('退出登录'),
        content: const Text('退出后需要重新输入密钥才能登录。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(c).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const ValueKey('profile-sign-out-confirm'),
            onPressed: () => Navigator.of(c).pop(true),
            child: const Text('退出'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await signOut(context, ref);
  }

  @override
  void dispose() {
    _name.dispose();
    _title.dispose();
    super.dispose();
  }

  /// Typing clears a shown error and re-checks whether there is
  /// anything to save.
  void _changed(String _) => setState(() => _error = null);

  void _seed(oh.HumanProfile? p, oh.HumanSession? session) {
    if (_seeded) return;
    final name = p?.displayName ?? session?.displayName;
    if (name == null) return;
    // The server's copy replaces the session's, unless the person has
    // already started typing.
    final untouched = _name.text.isEmpty || _name.text == session?.displayName;
    if (untouched) _name.text = name;
    if (_title.text.isEmpty) _title.text = p?.title ?? '';
    _seeded = p != null;
  }

  bool _dirty(oh.HumanProfile? p, oh.HumanSession? s) {
    final name = _name.text.trim();
    if (name.isEmpty) return false;
    return name != (p?.displayName ?? s?.displayName ?? '') ||
        _title.text.trim() != (p?.title ?? '');
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    if (name.isEmpty) {
      setState(() => _error = '名字不能为空');
      return;
    }
    if (name.contains('@')) {
      setState(() => _error = '名字里不能有 @（群里用它来提及成员）');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref
          .read(myProfileProvider.notifier)
          .save(displayName: name, title: _title.text.trim());
      if (!mounted) return;
      Haptic.tick();
      toast(context, '已保存');
      Navigator.of(context).maybePop();
    } catch (e) {
      if (mounted) setState(() => _error = '无法保存：${plainError(e)}');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _pickPicture() async {
    if (_picturing) return;
    final picked =
        await FilesIo.pick(const ['png', 'jpg', 'jpeg', 'gif', 'webp']);
    if (picked.isEmpty) return;
    setState(() {
      _picturing = true;
      _error = null;
    });
    try {
      final f = picked.first;
      var bytes = f.bytes;
      String? mime = f.mime;
      if (bytes.length > avatarMaxBytes) {
        // Large photos are scaled down here rather than refused.
        bytes = await shrinkForAvatar(bytes);
        mime = 'image/png';
      }
      if (bytes.length > avatarMaxBytes) {
        throw StateError('图片太大（最多 1 MB）');
      }
      await ref.read(myProfileProvider.notifier).setAvatar(bytes, mime: mime);
      if (mounted) toast(context, '头像已更新');
    } catch (e) {
      if (mounted) {
        setState(() => _error = e is StateError
            ? e.message
            : '无法更新头像：${plainError(e)}');
      }
    } finally {
      if (mounted) setState(() => _picturing = false);
    }
  }

  Future<void> _removePicture() async {
    setState(() {
      _picturing = true;
      _error = null;
    });
    try {
      await ref.read(myProfileProvider.notifier).removeAvatar();
      if (mounted) toast(context, '已恢复默认头像');
    } catch (e) {
      if (mounted) setState(() => _error = '无法移除头像：${plainError(e)}');
    } finally {
      if (mounted) setState(() => _picturing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final profile = ref.watch(myProfileProvider);
    final session = ref.watch(currentHumanProvider);
    _seed(profile, session);
    final picture = People.instance.resolve(profile?.avatarUrl);
    final shownName =
        _name.text.trim().isEmpty ? (session?.displayName ?? '') : _name.text.trim();

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(Sp.x6, Sp.x2, Sp.x6, Sp.x6),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text('个人资料', style: Ty.title.copyWith(fontSize: 18)),
              ),
              DkIconButton(
                glyph: Glyph.close,
                label: '关闭',
                onTap: () => Navigator.of(context).pop(),
              ),
            ],
          ),
          const SizedBox(height: Sp.x5),
          Center(
            child: Semantics(
              button: true,
              label: '更换头像',
              child: GestureDetector(
                key: const ValueKey('profile-avatar'),
                onTap: _picturing ? null : _pickPicture,
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    PersonAvatar(
                      name: shownName.isEmpty ? '?' : shownName,
                      id: profile?.id ?? session?.id,
                      imageUrl: picture,
                      me: picture == null,
                      size: 88,
                    ),
                    Positioned(
                      right: -2,
                      bottom: -2,
                      child: Container(
                        width: 30,
                        height: 30,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: Dk.p3,
                          border: Border.all(color: Dk.p1, width: 2),
                        ),
                        child: _picturing
                            ? SizedBox.square(
                                dimension: 14,
                                child: CircularProgressIndicator(
                                  strokeWidth: Sz.stroke,
                                  color: Dk.t2,
                                ),
                              )
                            : GlyphIcon(Glyph.edit, size: 14, color: Dk.t1),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: Sp.x3),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              TextButton(
                key: const ValueKey('profile-pick-avatar'),
                onPressed: _picturing ? null : _pickPicture,
                child: const Text('更换头像'),
              ),
              if (picture != null)
                TextButton(
                  key: const ValueKey('profile-remove-avatar'),
                  onPressed: _picturing ? null : _removePicture,
                  child: Text('恢复默认', style: TextStyle(color: Dk.t2)),
                ),
            ],
          ),
          const SizedBox(height: Sp.x4),
          Text('名字', style: Ty.label),
          const SizedBox(height: Sp.x15),
          TextField(
            key: const ValueKey('profile-name'),
            controller: _name,
            maxLength: profileNameMax,
            maxLengthEnforcement: MaxLengthEnforcement.enforced,
            textInputAction: TextInputAction.next,
            onChanged: _changed,
            decoration: const InputDecoration(
              hintText: '别人在群聊和对话里看到的名字',
              counterText: '',
            ),
          ),
          const SizedBox(height: Sp.x4),
          Text('身份（可选）', style: Ty.label),
          const SizedBox(height: Sp.x15),
          TextField(
            key: const ValueKey('profile-title'),
            controller: _title,
            maxLength: profileTitleMax,
            maxLengthEnforcement: MaxLengthEnforcement.enforced,
            decoration: const InputDecoration(
              hintText: '例如：产品设计 · 上海',
              counterText: '',
            ),
            onChanged: _changed,
            onSubmitted: (_) => _save(),
          ),
          if (_error != null) ...[
            const SizedBox(height: Sp.x3),
            Text(
              _error!,
              key: const ValueKey('profile-error'),
              style: Ty.small.copyWith(color: Dk.signal),
            ),
          ],
          const SizedBox(height: Sp.x5),
          DkButton(
            key: const ValueKey('profile-save'),
            label: '保存',
            kind: DkButtonKind.primary,
            expand: true,
            busy: _saving,
            onTap: _dirty(profile, session) ? _save : null,
          ),
          const SizedBox(height: Sp.x3),
          DkButton(
            key: const ValueKey('profile-sign-out'),
            label: '退出登录',
            kind: DkButtonKind.danger,
            expand: true,
            onTap: _saving ? null : _signOut,
          ),
        ],
      ),
    );
  }
}

/// Scale a large picture down to a 512px PNG (then 256px if still too
/// big) so it fits the server's 1 MB limit.
Future<Uint8List> shrinkForAvatar(Uint8List bytes) async {
  for (final edge in const [512, 256]) {
    final codec = await ui.instantiateImageCodec(bytes, targetWidth: edge);
    final frame = await codec.getNextFrame();
    final data = await frame.image.toByteData(format: ui.ImageByteFormat.png);
    frame.image.dispose();
    if (data == null) break;
    final out = data.buffer.asUint8List();
    if (out.length <= avatarMaxBytes) return out;
    bytes = out;
  }
  return bytes;
}

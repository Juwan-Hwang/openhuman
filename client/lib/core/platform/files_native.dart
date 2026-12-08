/// Native file plumbing: temp files, the save dialog, the system opener.
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:fvp/fvp.dart' as fvp;
import 'package:open_filex/open_filex.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:video_player/video_player.dart';

import 'open_outcome.dart';

export 'open_outcome.dart';

bool get _desktop => Platform.isWindows || Platform.isMacOS || Platform.isLinux;

/// Save to a place the person picks (desktop) or the app's documents
/// folder (phones). Returns where it went, or null when cancelled.
Future<String?> saveBytes(String name, Uint8List bytes, String mime) async {
  if (_desktop) {
    final loc = await getSaveLocation(suggestedName: name);
    if (loc == null) return null;
    await File(loc.path).writeAsBytes(bytes);
    return loc.path;
  }
  final dir = await getApplicationDocumentsDirectory();
  final f = File(p.join(dir.path, name));
  await f.writeAsBytes(bytes);
  return f.path;
}

Future<File> _temp(String name, Uint8List bytes) async {
  final dir = await getTemporaryDirectory();
  final f = File(p.join(dir.path, 'openhuman-${_plain(name)}'));
  await f.writeAsBytes(bytes);
  return f;
}

/// A name that is safe as one path segment.
String _plain(String name) => name.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');

/// Write to a temp file and hand it to the system player or viewer.
///
/// Phones cannot take a `file://` link (Android refuses to share one with
/// another app), so there the file goes through open_filex, which shares
/// it as a `content://` URI from its own FileProvider (Android) or a
/// document controller (iOS). Desktops open the path as before.
Future<OpenOutcome> openBytes(String name, Uint8List bytes, String mime) async {
  final f = await _temp(name, bytes);
  if (Platform.isAndroid || Platform.isIOS) {
    final r = await OpenFilex.open(f.path, type: mime);
    return switch (r.type) {
      ResultType.done => OpenOutcome.opened,
      ResultType.noAppToOpen => OpenOutcome.noApp,
      _ => OpenOutcome.failed,
    };
  }
  return await launchUrl(Uri.file(f.path))
      ? OpenOutcome.opened
      : OpenOutcome.noApp;
}

/// A player for bytes already in memory.
Future<VideoPlayerController> videoFromBytes(
  String name,
  Uint8List bytes,
  String mime,
) async =>
    VideoPlayerController.file(await _temp(name, bytes));

/// video_player has no Windows or Linux backend of its own; fvp (libmdk)
/// plays clips there.
void registerVideoBackends() {
  if (Platform.isWindows || Platform.isLinux) {
    fvp.registerWith(options: {
      'platforms': ['windows', 'linux'],
    });
  }
}

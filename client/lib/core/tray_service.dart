/// Keeps the console running in the tray when the window is closed.
///
/// This is a console for a service that talks to you — closing the
/// window should not mean the agent cannot reach you. The close button
/// hides the window and leaves an icon in the tray; quitting is a
/// deliberate choice from that icon's menu.
library;

import 'dart:io';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb, visibleForTesting;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show MissingPluginException;
import 'package:path/path.dart' as p;
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';

import '../app/tokens.dart';
import '../widgets/window_chrome.dart';

/// Owns the tray icon and intercepts the window's close event.
class TrayService with WindowListener, TrayListener {
  TrayService._();

  static final TrayService instance = TrayService._();

  bool _initialised = false;

  /// True on a desktop where this service owns the window (Windows, Linux).
  bool get active => _initialised;

  /// True once the user has asked to really quit from the tray menu.
  bool _quitting = false;

  /// Wires the window listener, the tray and its menu.
  Future<void> initialize() async {
    if (_initialised || kIsWeb) return;
    if (!Platform.isWindows && !Platform.isLinux) return;
    _initialised = true;
    final windows = Platform.isWindows;
    // Windows gets the console's own title bar; Linux keeps the
    // desktop's, which users there expect to match their theme.
    WindowChrome.enabled = windows;

    await windowManager.ensureInitialized();

    // The console draws its own title bar (widgets/window_chrome.dart):
    // the system caption is hidden, and the floor colour is set before
    // the first frame so the window never flashes white.
    final options = WindowOptions(
      size: const Size(1320, 840),
      minimumSize: windows ? const Size(880, 560) : const Size(380, 560),
      center: true,
      title: 'OpenHuman',
      backgroundColor: Dk.bg,
      titleBarStyle: windows ? TitleBarStyle.hidden : TitleBarStyle.normal,
      windowButtonVisibility: !windows,
    );
    await windowManager.waitUntilReadyToShow(options, () async {
      await windowManager.show();
      await windowManager.focus();
    });

    // The interception itself: the close event is refused unless the
    // quit item in the tray menu was what asked for it.
    windowManager.setPreventClose(true);
    windowManager.addListener(this);

    // Only with a tray icon does hiding on close leave a way back. Without
    // one (no icon, or a plugin that fails), close quits as usual instead of
    // leaving an invisible window behind.
    try {
      trayManager.addListener(this);
      if (!await _setTrayIcon()) {
        throw StateError('no tray icon');
      }
      await _setToolTip('OpenHuman');
      await _setMenu();
      _trayUp = true;
    } catch (e) {
      debugPrint('[Tray] unavailable, closing the window quits: $e');
      trayManager.removeListener(this);
      await windowManager.setPreventClose(false);
    }
  }

  /// Whether the tray icon and its menu are up (the way back to a hidden
  /// window).
  bool _trayUp = false;

  /// How many people are waiting on a reply, for the tray's hover text.
  int _waiting = -1;

  /// Keep the tray's hover text on whether anyone is waiting on me, so
  /// a glance at the taskbar answers it without opening the window.
  Future<void> setWaiting(int count) async {
    if (!_trayUp || count == _waiting) return;
    _waiting = count;
    await _setToolTip(trayTooltip(count));
  }

  /// Sets the tray's hover text where the platform has one.
  ///
  /// tray_manager implements `setToolTip` on Windows and macOS only; its
  /// Linux plugin has no such method and answers MissingPluginException.
  /// Uncaught, that aborted `main()` before `runApp` and left Linux users
  /// with a blank window. Linux trays (AppIndicator) show no hover text, so
  /// the call is skipped there; the guard below covers any other platform
  /// plugin that turns out not to implement it.
  Future<void> _setToolTip(String text) => setTrayToolTip(text);

  /// Windows wants an .ico, and the runner's own icon is not copied into
  /// the build output — so it ships as an asset and is read from beside
  /// the executable. Without a resolved icon the tray stays empty and
  /// the window would then have no way back.
  Future<bool> _setTrayIcon() async {
    final exeDir = p.dirname(Platform.resolvedExecutable);
    final candidates = Platform.isWindows
        ? <String>[
            p.join(exeDir, 'data', 'flutter_assets', 'assets', 'tray_icon.ico'),
            p.join(exeDir, 'app_icon.ico'),
            'assets/tray_icon.ico',
            'windows/runner/resources/app_icon.ico',
          ]
        // Linux bundles assets under data/flutter_assets beside the binary.
        : <String>[
            p.join(exeDir, 'data', 'flutter_assets', 'assets', 'tray_icon.png'),
            'assets/tray_icon.png',
          ];

    for (final candidate in candidates) {
      if (File(candidate).existsSync()) {
        await trayManager.setIcon(candidate);
        return true;
      }
    }
    debugPrint('[Tray] no icon found at: ${candidates.join(", ")}');
    return false;
  }

  Future<void> _setMenu() => trayManager.setContextMenu(
        Menu(
          items: [
            MenuItem(
              key: 'show',
              label: '打开 OpenHuman',
            ),
            MenuItem.separator(),
            MenuItem(
              key: 'quit',
              label: '退出',
            ),
          ],
        ),
      );

  Future<void> _showWindow() async {
    await windowManager.show();
    await windowManager.focus();
  }

  // ── WindowListener ──────────────────────────────────────────

  @override
  void onWindowClose() async {
    if (_quitting) {
      await windowManager.destroy();
      return;
    }
    if (!_trayUp) {
      await windowManager.destroy();
      return;
    }
    // Hide rather than exit. The connection stays up, so a message
    // arriving while the window is closed is not lost.
    await windowManager.hide();
  }

  // ── TrayListener ────────────────────────────────────────────

  @override
  void onTrayIconMouseDown() async {
    // A single click is enough on Windows, where the tray icon is
    // always visible. On Linux the indicator opens its menu instead,
    // which carries 打开 OpenHuman.
    await _showWindow();
  }

  @override
  void onTrayIconRightMouseDown() => trayManager.popUpContextMenu();

  @override
  void onTrayMenuItemClick(MenuItem menuItem) async {
    switch (menuItem.key) {
      case 'show':
        await _showWindow();
      case 'quit':
        _quitting = true;
        await trayManager.destroy();
        // Now that the flag is set, closing actually closes.
        await windowManager.close();
    }
  }
}

/// Sets the tray's hover text where the platform has one.
///
/// tray_manager implements `setToolTip` on Windows and macOS only; its
/// Linux plugin has no such method and answers MissingPluginException.
/// Uncaught, that aborted `main()` before `runApp` and left Linux users
/// with a blank window (BUG-01). Linux trays (AppIndicator) show no hover
/// text, so the call is skipped there; the catch covers any other platform
/// plugin that turns out not to implement it.
@visibleForTesting
Future<void> setTrayToolTip(String text, {TargetPlatform? platform}) async {
  if (!trayToolTipSupported(platform ?? defaultTargetPlatform)) return;
  try {
    await trayManager.setToolTip(text);
  } on MissingPluginException {
    debugPrint('[Tray] setToolTip not implemented on this platform');
  }
}

/// Whether tray_manager can set a hover text on [platform]: Windows and
/// macOS only (its Linux plugin has no `setToolTip`).
bool trayToolTipSupported(TargetPlatform platform) =>
    platform == TargetPlatform.windows || platform == TargetPlatform.macOS;

/// The tray's hover text.
String trayTooltip(int waiting) =>
    waiting <= 0 ? 'OpenHuman' : 'OpenHuman · $waiting 条待回复';

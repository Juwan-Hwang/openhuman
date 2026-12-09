/// The signed-in human's own profile (`/v1/me`), and the wiring that keeps
/// [People] current: the session greeting, `profile.updated` pushes for
/// anyone in the user's rooms, and the user's own edits.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:openhuman_sdk_dart/openhuman.dart' as oh;

import 'people.dart';
import 'sdk_provider.dart';

/// The longest name the server accepts.
const int profileNameMax = 40;
const int profileTitleMax = 60;

/// The largest picture the server accepts.
const int avatarMaxBytes = 1024 * 1024;

final myProfileProvider =
    StateNotifierProvider<MyProfileNotifier, oh.HumanProfile?>((ref) {
  return MyProfileNotifier(ref);
});

class MyProfileNotifier extends StateNotifier<oh.HumanProfile?> {
  MyProfileNotifier(this._ref) : super(null) {
    final client = _ref.read(openHumanClientProvider);
    People.instance.resolve = client.resolveUrl;

    _updates = client.profileUpdates.listen(_onUpdate);
    _raw = client.rawEvents.listen((e) {
      if (e.eventType == 'session.connected') {
        final me = client.currentHuman;
        if (me != null) {
          People.instance.put(
            me.id,
            name: me.displayName,
            avatarUrl: me.avatarUrl,
            me: true,
          );
        }
        unawaited(load());
      }
    });
    if (client.currentState == oh.ConnectionState.connected) {
      unawaited(load());
    }
  }

  final Ref _ref;
  StreamSubscription<oh.ProfileUpdate>? _updates;
  StreamSubscription<oh.OpenHumanEvent>? _raw;

  /// Read the profile from the server. Failures keep what is known: the
  /// session greeting already carries the name.
  Future<void> load() async {
    oh.HumanProfile p;
    try {
      p = await _ref.read(openHumanClientProvider).getMe();
    } catch (e) {
      // An older server has no /v1/me; the session name still shows (and
      // currentHumanProvider is seeded from the SDK's session, so a failed
      // read here no longer leaves the console not knowing who it is).
      debugPrint('[Profile] /v1/me failed: $e');
      return;
    }
    // Outside the try: a failure to publish must not pass for a failed
    // fetch and vanish.
    if (mounted) _adopt(p);
  }

  /// Save a new name and title. Throws with the server's reason.
  Future<oh.HumanProfile> save({String? displayName, String? title}) async {
    final p = await _ref
        .read(openHumanClientProvider)
        .updateMe(displayName: displayName, title: title);
    _adopt(p);
    return p;
  }

  /// Upload a new picture. Throws with the server's reason.
  Future<oh.HumanProfile> setAvatar(Uint8List bytes, {String? mime}) async {
    final p = await _ref
        .read(openHumanClientProvider)
        .uploadAvatar(bytes, mime: mime);
    _adopt(p);
    return p;
  }

  /// Back to the initials avatar.
  Future<oh.HumanProfile> removeAvatar() async {
    final p = await _ref.read(openHumanClientProvider).deleteAvatar();
    _adopt(p);
    return p;
  }

  void _onUpdate(oh.ProfileUpdate u) {
    final p = u.profile;
    final mine = p.id == (state?.id ?? People.instance.meId ??
        _ref.read(currentHumanProvider)?.id);
    if (mine) {
      _adopt(p);
    } else {
      People.instance.put(p.id, name: p.displayName, avatarUrl: p.avatarUrl);
    }
    // A room's member list carries names too: refetch the one it came in.
    if (u.conversationId != p.id) {
      _ref.invalidate(roomInfoProvider(u.conversationId));
    }
  }

  void _adopt(oh.HumanProfile p) {
    if (p.id.isEmpty) return;
    state = p;
    People.instance.put(
      p.id,
      name: p.displayName,
      avatarUrl: p.avatarUrl,
      me: true,
    );
    final current = _ref.read(currentHumanProvider);
    if (current == null ||
        current.id != p.id ||
        current.displayName != p.displayName ||
        current.avatarUrl != p.avatarUrl) {
      _ref.read(currentHumanProvider.notifier).state = oh.HumanSession(
        id: p.id,
        displayName: p.displayName,
        avatarUrl: p.avatarUrl,
      );
    }
  }

  @override
  void dispose() {
    _updates?.cancel();
    _raw?.cancel();
    super.dispose();
  }
}

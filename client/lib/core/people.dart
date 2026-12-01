/// The people the console knows by face: the signed-in human and the
/// members of their rooms, each with their current name and picture.
///
/// Names and pictures change while the app is open (someone edits their
/// profile, a `profile.updated` push arrives), and a dozen widgets show
/// them: list rows, chat headers, message heads, member lists. They all
/// read from this one registry, so one change redraws every place at
/// once. It is a plain [ChangeNotifier] rather than a provider so that
/// [PersonAvatar] keeps working in widget tests without a ProviderScope.
library;

import 'package:flutter/foundation.dart';

/// One person's current face.
@immutable
class Face {
  const Face({required this.name, this.avatarUrl});

  final String name;

  /// Absolute URL of their picture; `null` draws the initials avatar.
  final String? avatarUrl;

  @override
  bool operator ==(Object other) =>
      other is Face && other.name == name && other.avatarUrl == avatarUrl;

  @override
  int get hashCode => Object.hash(name, avatarUrl);
}

class People extends ChangeNotifier {
  People._();

  static final People instance = People._();

  final Map<String, Face> _byId = {};
  String? _meId;

  /// Turns a server path (`/v1/avatars/…`) into an absolute URL. Set by
  /// the app once it knows the server.
  String? Function(String? url) resolve = (u) => u;

  /// The signed-in human's id, once known.
  String? get meId => _meId;

  /// The signed-in human's face, once known.
  Face? get me => _meId == null ? null : _byId[_meId];

  /// A person by id.
  Face? byId(String? id) => id == null ? null : _byId[id];

  /// A person by their exact display name, only when exactly one known
  /// person has it (two members can share a name; then nobody matches).
  /// Never the signed-in human: a caller who happens to share their name
  /// is not them.
  Face? byName(String? name) {
    if (name == null || name.isEmpty) return null;
    Face? hit;
    for (final e in _byId.entries) {
      if (e.key == _meId) continue;
      final f = e.value;
      if (f.name == name) {
        if (hit != null) return null;
        hit = f;
      }
    }
    return hit;
  }

  /// The name to show for [id]: the live one when known, else [fallback].
  String nameFor(String? id, String fallback) => byId(id)?.name ?? fallback;

  /// Record what is now true about [id]. Returns whether anything changed.
  bool put(String id, {required String name, String? avatarUrl, bool me = false}) {
    if (id.isEmpty) return false;
    final face = Face(
      name: name.isEmpty ? (_byId[id]?.name ?? id) : name,
      avatarUrl: resolve(avatarUrl),
    );
    final meChanged = me && _meId != id;
    if (me) _meId = id;
    if (_byId[id] == face && !meChanged) return false;
    _byId[id] = face;
    notifyListeners();
    return true;
  }

  /// Take in a room's member list (`GET /v1/rooms/:id` → `members`).
  void absorbMembers(Iterable<Map<String, dynamic>> members) {
    var changed = false;
    for (final m in members) {
      final id = (m['participant_id'] ?? m['human_id']) as String?;
      final name = m['display_name'] as String?;
      if (id == null || name == null) continue;
      final face = Face(
        name: name,
        avatarUrl: resolve(m['avatar_url'] as String?),
      );
      if (_byId[id] != face) {
        _byId[id] = face;
        changed = true;
      }
    }
    if (changed) notifyListeners();
  }

  /// Forget everyone (sign-out).
  void clear() {
    if (_byId.isEmpty && _meId == null) return;
    _byId.clear();
    _meId = null;
    notifyListeners();
  }
}

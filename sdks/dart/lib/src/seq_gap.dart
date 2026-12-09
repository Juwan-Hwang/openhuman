/// Spotting messages a room push skipped.
///
/// Every room message carries its place in the room log (`room_seq`).
/// Pushes arrive in order, so one that lands more than one past the last
/// seen means the ones between were sent while this device had no socket
/// (or the frame was lost on the way). They are still on the server.
library;

/// The newest `room_seq` seen per room, and whether a new one skips.
class RoomSeqTracker {
  final Map<String, int> _last = {};

  /// The newest seq seen in [roomId], if any.
  int? lastSeen(String roomId) => _last[roomId];

  /// Record [seq] seen in [roomId] (from history or a push). Returns the
  /// seq to fetch after when this one skips past messages never seen,
  /// otherwise null. The first seq ever seen in a room is not a gap:
  /// nothing is known about that room yet.
  int? observe(String roomId, int seq) {
    final last = _last[roomId];
    if (last == null || seq > last) _last[roomId] = seq;
    if (last != null && seq > last + 1) return last;
    return null;
  }

  /// Forget a room (left, dissolved, signed out).
  void forget(String roomId) => _last.remove(roomId);

  /// Forget everything.
  void clear() => _last.clear();
}

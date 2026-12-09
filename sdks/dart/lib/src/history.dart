/// History types — what a console fetches over HTTP on startup.
///
/// The WebSocket backlog carries only undelivered messages, so a newly
/// opened console would otherwise show an empty timeline. These mirror the
/// shapes returned by `GET /v1/conversations` and
/// `GET /v1/conversations/:id/messages`.
library;

import 'attachments.dart';

/// A conversation as returned by the history endpoint.
class HistoryConversation {
  const HistoryConversation({
    required this.id,
    this.agentId,
    this.agentName,
    this.humanId,
    this.lastMessageAt,
    this.createdAt,
    this.type,
    this.title,
    this.memberCount,
  });

  factory HistoryConversation.fromJson(Map<String, dynamic> json) {
    return HistoryConversation(
      id: json['id'] as String? ?? '',
      agentId: json['agent_id'] as String?,
      agentName: json['agent_name'] as String?,
      humanId: json['human_id'] as String?,
      lastMessageAt: _parseDate(json['last_message_at']),
      createdAt: _parseDate(json['created_at']),
      type: json['type'] as String?,
      title: json['title'] as String?,
      memberCount: json['member_count'] as int?,
    );
  }

  final String id;
  final String? agentId;

  /// Display name of the agent, as the console should show it.
  final String? agentName;
  final String? humanId;
  final DateTime? lastMessageAt;
  final DateTime? createdAt;

  /// `"group"` for a room, `"agent_human"` otherwise (§10.3).
  final String? type;

  /// Room title (groups only).
  final String? title;

  /// Participant count — shown next to the group marker (§10.3).
  final int? memberCount;

  /// Whether this conversation is a group room.
  bool get isGroup => type == 'group';

  /// Most recent activity wins; conversations without a timestamp fall to
  /// the bottom rather than pretending to be epoch-old.
  DateTime get sortKey => lastMessageAt ?? createdAt ?? DateTime(0);
}

/// A message as returned by the history endpoint.
class HistoryMessage {
  const HistoryMessage({
    required this.id,
    required this.conversationId,
    required this.senderId,
    required this.senderType,
    this.senderName,
    this.text = '',
    this.images = const [],
    this.createdAt,
    this.request,
    this.attachments = const [],
    this.roomSeq,
  });

  factory HistoryMessage.fromJson(Map<String, dynamic> json) {
    return HistoryMessage(
      id: json['id'] as String? ?? '',
      conversationId: json['conversation_id'] as String? ?? '',
      senderId: json['sender_id'] as String? ?? '',
      senderType: json['sender_type'] as String? ?? 'agent',
      senderName: json['sender_name'] as String?,
      text: json['text'] as String? ?? '',
      images:
          (json['images'] as List? ?? const []).whereType<String>().toList(),
      createdAt: _parseDate(json['created_at']),
      request: json['request'] is Map<String, dynamic>
          ? json['request'] as Map<String, dynamic>
          : null,
      attachments: attachmentsIn(json),
      roomSeq: _asInt(json['room_seq']),
    );
  }

  /// A row of `GET /v1/rooms/:id/messages`: it names no conversation
  /// and no sender type, so those come from the room and the sender id
  /// (people are `hum_…`, tools speaking for someone are agents).
  factory HistoryMessage.fromRoomJson(
    Map<String, dynamic> json, {
    required String roomId,
  }) {
    final sender = json['sender_id'] as String? ?? '';
    final type = json['sender_type'] as String? ??
        (sender.startsWith('hum_') ? 'human' : 'agent');
    return HistoryMessage.fromJson({
      ...json,
      'conversation_id': json['conversation_id'] ?? roomId,
      'sender_type': type,
    });
  }

  /// Position in the room log (`room_seq`), for room messages.
  final int? roomSeq;

  /// Files posted with this message (a room message, a 1:1 reply).
  final List<FileAttachment> attachments;

  /// The request's shape as the server recorded it: for an API task its
  /// kind (`"api"`), endpoint, answer contract, spec and deadline.
  final Map<String, dynamic>? request;

  final String id;
  final String conversationId;
  final String senderId;
  final String senderType;

  /// `"human"` or `"agent"`.
  final String? senderName;
  final String text;
  final List<String> images;
  final DateTime? createdAt;
}

int? _asInt(Object? v) => v is int ? v : (v is num ? v.toInt() : null);

DateTime? _parseDate(Object? value) {
  if (value is! String || value.isEmpty) return null;
  return DateTime.tryParse(value) ?? _parseDisplayDate(value);
}

/// `Wed 2026-12-09 12:24 PM CST (UTC+08:00)` — the server's readable
/// timestamp, which some responses carry instead of RFC 3339. Read as the
/// instant it names, so a row with it still sorts by its real time
/// instead of falling to the bottom.
final RegExp _displayDate = RegExp(
  r'(\d{4})-(\d{2})-(\d{2})\s+(\d{1,2}):(\d{2})(?::(\d{2}))?\s*(AM|PM)?'
  r'.*?\(UTC([+-])(\d{2}):?(\d{2})\)',
  caseSensitive: false,
);

DateTime? _parseDisplayDate(String s) {
  final m = _displayDate.firstMatch(s);
  if (m == null) return null;
  int g(int i) => int.parse(m.group(i)!);
  var hour = g(4);
  final ampm = m.group(7)?.toUpperCase();
  if (ampm == 'PM' && hour < 12) hour += 12;
  if (ampm == 'AM' && hour == 12) hour = 0;
  final sign = m.group(8) == '-' ? -1 : 1;
  final offset = Duration(hours: g(9), minutes: g(10)) * sign;
  final local = DateTime.utc(
    g(1), g(2), g(3), hour, g(5), m.group(6) == null ? 0 : g(6));
  return local.subtract(offset);
}

/// Exposed for tests: how a server timestamp string is read.
DateTime? parseServerDate(Object? value) => _parseDate(value);

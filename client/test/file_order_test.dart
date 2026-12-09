// A message with files sits in the timeline by when it was said, like
// every other line: what is said after it lands below it, for the one
// who sent it and for everyone else, in a room and in a 1:1 (reported
// 2026-12-09: a sent file stayed pinned at the bottom of the chat and
// newer lines appeared above it). A file that did not go out keeps its
// 未发送 and its retry.

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_chat_types/flutter_chat_types.dart' as types;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openhuman_client/core/files_io.dart';
import 'package:openhuman_client/core/tasks.dart';
import 'package:openhuman_client/core/sdk_provider.dart';
import 'package:openhuman_client/features/chat/chat_controller.dart';
import 'package:openhuman_client/features/chat/message_adapter.dart';
import 'package:openhuman_sdk_dart/openhuman.dart' as oh;

import 'visual/harness.dart';

Future<void> _settle() async {
  for (var i = 0; i < 8; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

oh.HistoryMessage _rm(int seq, String text, {String who = 'hum_bob'}) =>
    oh.HistoryMessage(
      id: 'msg_r$seq',
      conversationId: 'room_1',
      senderId: who,
      senderType: 'human',
      senderName: who == 'hum_me' ? '黄治文' : '小明',
      text: text,
      createdAt: DateTime.utc(2026, 12, 9, 4, 13, seq),
      roomSeq: seq,
    );

/// A room log on the server that my posts go into.
class _RoomClient extends FakeClient {
  final room = <oh.HistoryMessage>[_rm(1, '1'), _rm(2, '对方的')];

  /// Push my post back before the post itself answers (the server
  /// broadcasts first).
  bool echoFirst = false;

  /// Leave room_seq out of the post's answer (only the push carries it).
  bool seqOnlyOnPush = false;

  /// The next post is refused with this code.
  String? refuse;

  @override
  Future<List<oh.HistoryMessage>> fetchMessages(
    String conversationId, {
    int limit = 100,
  }) async {
    if (conversationId == 'room_1') return List.of(room);
    return super.fetchMessages(conversationId, limit: limit);
  }

  @override
  Future<List<oh.HistoryMessage>> fetchRoomMessagesSince(
    String roomId, {
    int afterSeq = 0,
    int limit = 200,
  }) async =>
      [for (final m in room) if ((m.roomSeq ?? 0) > afterSeq) m];

  @override
  Future<Map<String, dynamic>> postRoomMessage(
    String roomId, {
    String text = '',
    List<String> fileIds = const [],
  }) async {
    roomPosts.add((roomId, text, List.of(fileIds)));
    final code = refuse;
    if (code != null) {
      refuse = null;
      throw HttpException('POST failed with 500: {"error":{"code":"$code"}}');
    }
    final seq = room.length + 1;
    final m = oh.HistoryMessage(
      id: 'msg_r$seq',
      conversationId: roomId,
      senderId: 'hum_me',
      senderType: 'human',
      senderName: '黄治文',
      text: text,
      createdAt: DateTime.now().toUtc(),
      roomSeq: seq,
      attachments: [
        for (final id in fileIds)
          oh.FileAttachment(fileId: id, filename: '方案.pdf'),
      ],
    );
    room.add(m);
    if (echoFirst) {
      push(m);
      await _settle();
    } else {
      // The push follows the answer.
      scheduleMicrotask(() => push(m));
    }
    return {
      'id': m.id,
      if (!seqOnlyOnPush) 'room_seq': seq,
      'text': text,
    };
  }

  /// Someone says something in the room.
  void say(String text, {String who = 'hum_bob'}) {
    final m = _rm(room.length + 1, text, who: who);
    room.add(m);
    push(m);
  }

  /// A push as the socket delivers it: raw event first, then typed.
  void push(oh.HistoryMessage m) {
    raw.add(oh.OpenHumanEvent(
      eventId: 'evt_${m.id}',
      eventType: 'message.received',
      conversationId: m.conversationId,
      timestamp: DateTime.now(),
      data: {
        'message_id': m.id,
        'sender_id': m.senderId,
        'sender_type': m.senderType,
        'sender_name': m.senderName,
        'text': m.text,
        if (m.roomSeq != null) 'room_seq': m.roomSeq,
        if (m.attachments.isNotEmpty)
          'attachments': [
            for (final a in m.attachments)
              {
                'file_id': a.fileId,
                'filename': a.filename,
                'mime_type': 'application/pdf',
                'size_bytes': 2048,
              },
          ],
      },
    ));
    msgs.add(oh.MessageReceivedData(
      conversationId: m.conversationId,
      messageId: m.id,
      senderId: m.senderId,
      senderType: m.senderType,
      senderName: m.senderName,
      text: m.text,
    ));
  }
}

Future<(_RoomClient, ProviderContainer)> _open(
  String conv, {
  String me = 'hum_me',
}) async {
  final fake = _RoomClient();
  final c = ProviderContainer(overrides: [
    openHumanClientProvider.overrideWithValue(fake),
    currentHumanProvider.overrideWith(
      (ref) => oh.HumanSession(id: me, displayName: '黄治文'),
    ),
  ]);
  addTearDown(c.dispose);
  c.read(chatControllerProvider);
  await c.read(conversationListProvider.notifier).retry();
  c.read(activeConversationIdProvider.notifier).state = conv;
  await _settle();
  return (fake, c);
}

final _pdf = OutgoingFile(
  name: '方案.pdf',
  bytes: Uint8List(2048),
  mime: 'application/pdf',
);

/// The timeline newest first, each line as a short label: its words, or
/// `[file]` for a file.
List<String> _lines(ProviderContainer c) => [
      for (final m in c.read(chatControllerProvider))
        if (m is types.TextMessage)
          m.text
        else if (m is types.FileMessage || m is types.ImageMessage)
          '[file]',
    ];

void main() {
  tearDown(FilesIo.clearStored);

  group('a room, the one who sent the file', () {
    test('what is said after my file lands below it', () async {
      final (fake, c) = await _open('room_1');
      final ok = await c
          .read(chatControllerProvider.notifier)
          .sendWithFiles('', [_pdf]);
      expect(ok, isTrue);
      await _settle();
      expect(_lines(c).take(2), ['[file]', '对方的']);

      fake.say('收到');
      await _settle();
      fake.say('再来一句');
      await _settle();
      expect(_lines(c).take(4), ['再来一句', '收到', '[file]', '对方的']);
      // Drawn once.
      expect(_lines(c).where((l) => l == '[file]'), hasLength(1));
    });

    test('same when the room echoes my files before the post answers',
        () async {
      final (fake, c) = await _open('room_1');
      fake.echoFirst = true;
      await c
          .read(chatControllerProvider.notifier)
          .sendWithFiles('看看这个', [_pdf]);
      await _settle();
      fake.say('收到');
      await _settle();
      expect(_lines(c).take(4), ['收到', '看看这个', '[file]', '对方的']);
    });

    test('same when only the push carries the seq', () async {
      final (fake, c) = await _open('room_1');
      fake.seqOnlyOnPush = true;
      await c
          .read(chatControllerProvider.notifier)
          .sendWithFiles('', [_pdf]);
      await _settle();
      fake.say('收到');
      await _settle();
      expect(_lines(c).take(3), ['收到', '[file]', '对方的']);
    });

    test('someone speaking while my file uploads ends up above it', () async {
      final (fake, c) = await _open('room_1');
      final sending = c
          .read(chatControllerProvider.notifier)
          .sendWithFiles('', [_pdf]);
      // Said before my post reached the room: earlier in the log.
      fake.say('我先说');
      expect(await sending, isTrue);
      await _settle();
      fake.say('后来的');
      await _settle();
      expect(_lines(c).take(4), ['后来的', '[file]', '我先说', '对方的']);
    });

    test('a file that did not go out keeps 未发送 and its retry, then takes '
        'its place', () async {
      final (fake, c) = await _open('room_1');
      fake.refuse = 'boom';
      final ok = await c
          .read(chatControllerProvider.notifier)
          .sendWithFiles('', [_pdf]);
      expect(ok, isFalse);
      final failed = c
          .read(chatControllerProvider)
          .firstWhere((m) => m is types.FileMessage && m.id.startsWith('outgoing_'));
      expect(failed.status, types.Status.error);
      expect(failed.metadata?[kFailure], isNotNull);

      // Talk goes on below it.
      fake.say('你发的没收到');
      await _settle();
      expect(_lines(c).take(2), ['你发的没收到', '[file]']);
      expect(
        c.read(chatControllerProvider)[1].status,
        types.Status.error,
      );

      // Sent again: now in the room after that line.
      c.read(chatControllerProvider.notifier).retry(failed.id);
      await _settle();
      await _settle();
      final mine = c
          .read(chatControllerProvider)
          .firstWhere((m) => m.id == failed.id);
      expect(mine.status, types.Status.delivered);
      expect(_lines(c).take(2), ['[file]', '你发的没收到']);
      fake.say('这次收到了');
      await _settle();
      expect(_lines(c).take(3), ['这次收到了', '[file]', '你发的没收到']);
    });
  });

  group('a room, everyone else', () {
    test("someone's file sits in its place in the log", () async {
      final (fake, c) = await _open('room_1');
      final f = oh.HistoryMessage(
        id: 'msg_r3',
        conversationId: 'room_1',
        senderId: 'hum_bob',
        senderType: 'human',
        senderName: '小明',
        text: '',
        createdAt: DateTime.now().toUtc(),
        roomSeq: 3,
        attachments: const [
          oh.FileAttachment(fileId: 'file-0193f2a4c5d6', filename: '方案.pdf'),
        ],
      );
      fake.room.add(f);
      fake.push(f);
      await _settle();
      fake.say('看到了', who: 'hum_lin');
      await _settle();
      // My own line, still on its way, then theirs.
      c.read(chatControllerProvider.notifier).sendReply('我也看看');
      await _settle();
      fake.say('最后一句', who: 'hum_lin');
      await _settle();
      final lines = _lines(c);
      expect(lines.first, '最后一句');
      expect(lines.indexOf('看到了'), lessThan(lines.indexOf('[file]')));
      expect(lines.indexOf('[file]'), lessThan(lines.indexOf('对方的')));
    });
  });

  group('a 1:1 chat', () {
    test('what comes after my file lands below it', () async {
      final (fake, c) = await _open('cnv_lin');
      final ok = await c
          .read(chatControllerProvider.notifier)
          .sendWithFiles('', [_pdf]);
      expect(ok, isTrue);
      fake.msgs.add(const oh.MessageReceivedData(
        conversationId: 'cnv_lin',
        messageId: 'msg_after',
        senderId: 'agt_lin',
        senderType: 'agent',
        text: '收到文件了',
      ));
      await _settle();
      expect(_lines(c).take(2), ['收到文件了', '[file]']);
    });

    test('a file they send sits where it came, below what was before',
        () async {
      final (fake, c) = await _open('cnv_lin');
      fake.msgs.add(const oh.MessageReceivedData(
        conversationId: 'cnv_lin',
        messageId: 'msg_file',
        senderId: 'agt_lin',
        senderType: 'agent',
        text: '[文件] 报告.pdf (816.2 KB) 下载: '
            'https://oh.example/v1/files/file-77aa88bb99cc/content',
      ));
      await _settle();
      fake.msgs.add(const oh.MessageReceivedData(
        conversationId: 'cnv_lin',
        messageId: 'msg_next',
        senderId: 'agt_lin',
        senderType: 'agent',
        text: '看完说一声',
      ));
      await _settle();
      expect(_lines(c).take(2), ['看完说一声', '[file]']);
    });
  });
}

// Files on messages, `[文件]` lines, room.dissolved, and the two ways
// files are sent (a room post, a 1:1 reply) — fixtures follow
// server/tests/rooms.rs and server/tests/file_reply.rs.

import 'dart:convert';
import 'dart:io';

import 'package:openhuman_sdk_dart/openhuman.dart';
import 'package:test/test.dart';

const _att = {
  'file_id': 'file-0193f2a4c5d6e7f8',
  'filename': 'notes.txt',
  'mime_type': 'text/plain',
  'size_bytes': 11,
  'download_path': '/v1/files/file-0193f2a4c5d6e7f8/content',
  'caller_download_url':
      'https://oh.example/rooms/k/v1/files/file-0193f2a4c5d6e7f8/content',
};

void main() {
  group('attachmentsIn', () {
    test('reads data.attachments (message.received)', () {
      final a = attachmentsIn({
        'attachments': [_att],
      });
      expect(a, hasLength(1));
      expect(a.single.fileId, 'file-0193f2a4c5d6e7f8');
      expect(a.single.filename, 'notes.txt');
      expect(a.single.mimeType, 'text/plain');
      expect(a.single.sizeBytes, 11);
      expect(a.single.downloadPath, '/v1/files/file-0193f2a4c5d6e7f8/content');
      expect(a.single.callerDownloadUrl, contains('/rooms/k/'));
    });

    test('reads metadata.attachments (room message list)', () {
      final a = attachmentsIn({
        'id': 'msg_1',
        'metadata': {
          'attachments': [_att],
        },
      });
      expect(a.single.filename, 'notes.txt');
    });

    test('nothing, or junk, is empty', () {
      expect(attachmentsIn(null), isEmpty);
      expect(attachmentsIn({}), isEmpty);
      expect(attachmentsIn({'attachments': 'x'}), isEmpty);
      expect(
        attachmentsIn({
          'attachments': [
            {'filename': 'no id'},
          ],
        }),
        isEmpty,
      );
    });

    test('round-trips through toJson', () {
      final a = FileAttachment.fromJson(Map<String, dynamic>.from(_att));
      expect(FileAttachment.fromJson(a.toJson()), a);
    });

    test('history messages carry them', () {
      final m = HistoryMessage.fromJson({
        'id': 'msg_1',
        'sender_id': 'hum_a',
        'sender_type': 'human',
        'text': '',
        'attachments': [_att],
      });
      expect(m.attachments.single.fileId, 'file-0193f2a4c5d6e7f8');
    });
  });

  group('parseFileLines', () {
    test('takes [文件] lines out of the words', () {
      final (words, files) = parseFileLines(
        '给你\n[文件] 报告 v2.pdf (816.2 KB) 下载: '
        'https://oh.example/v1/files/file-77aa88bb99cc/content\n'
        '[文件] a.txt (11 B) 下载: https://oh.example/v1/files/file-11aa22bb33cc/content',
      );
      expect(words, '给你');
      expect(files.map((f) => f.fileId),
          ['file-77aa88bb99cc', 'file-11aa22bb33cc']);
      expect(files.first.filename, '报告 v2.pdf');
      expect(files.first.sizeBytes, (816.2 * 1024).round());
      expect(files.last.sizeBytes, 11);
      expect(files.first.downloadPath, '/v1/files/file-77aa88bb99cc/content');
    });

    test('a line without a file id stays in the words', () {
      const t = '[文件] x (1 B) 下载: https://elsewhere.example/x';
      final (words, files) = parseFileLines(t);
      expect(words, t);
      expect(files, isEmpty);
    });

    test('plain text passes through', () {
      expect(parseFileLines('你好').$1, '你好');
      expect(parseFileLines('你好').$2, isEmpty);
    });

    test('parseHumanSize', () {
      expect(parseHumanSize('11 B'), 11);
      expect(parseHumanSize('2 KB'), 2048);
      expect(parseHumanSize('1.5 MB'), (1.5 * 1024 * 1024).round());
      expect(parseHumanSize('?'), 0);
    });
  });

  group('RoomDissolved', () {
    test('reads the event data', () {
      final d = RoomDissolved.fromJson({
        'room_id': 'room_1',
        'room_title': 'work',
        'by_id': 'hum_owner',
        'by_name': '群主',
        'dissolved_at': '2026-12-09T03:00:00Z',
        'notice': '群主已解散群聊「work」',
        'replayed': true,
      });
      expect(d.roomId, 'room_1');
      expect(d.roomTitle, 'work');
      expect(d.byId, 'hum_owner');
      expect(d.notice, '群主已解散群聊「work」');
      expect(d.replayed, isTrue);
      expect(d.dissolvedAt, DateTime.utc(2026, 12, 9, 3));
    });

    test('falls back to the conversation id and a notice of its own', () {
      final d = RoomDissolved.fromJson({'room_title': '周会'},
          conversationId: 'room_9');
      expect(d.roomId, 'room_9');
      expect(d.notice, '群主已解散群聊「周会」');
      expect(d.replayed, isFalse);
    });
  });

  group('sending files', () {
    late HttpServer http;
    late OpenHumanClient c;
    final seen = <(String, String, Map<String, dynamic>)>[];
    final routes = <String, (int, Object)>{};

    setUp(() async {
      seen.clear();
      routes.clear();
      http = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      http.listen((req) async {
        final body = await utf8.decoder.bind(req).join();
        seen.add((
          req.method,
          req.uri.path,
          body.isEmpty ? {} : jsonDecode(body) as Map<String, dynamic>,
        ));
        final hit = routes['${req.method} ${req.uri.path}'];
        req.response.statusCode = hit?.$1 ?? 404;
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode(hit?.$2 ?? {}));
        await req.response.close();
      });
      c = OpenHumanClient()..useHttp('ws://127.0.0.1:${http.port}/ws', 'k');
    });
    tearDown(() async {
      await http.close(force: true);
      c.dispose();
    });

    test('postRoomMessage sends text and file_ids', () async {
      routes['POST /v1/rooms/room_1/messages'] = (
        201,
        {
          'id': 'msg_9',
          'room_seq': 4,
          'metadata': {
            'attachments': [_att],
          },
        },
      );
      final r = await c.postRoomMessage(
        'room_1',
        fileIds: ['file-0193f2a4c5d6e7f8'],
      );
      expect(seen.single.$3, {
        'text': '',
        'file_ids': ['file-0193f2a4c5d6e7f8'],
      });
      expect(r['id'], 'msg_9');
      expect(attachmentsIn(r).single.filename, 'notes.txt');
    });

    test('postRoomMessage without files sends no file_ids', () async {
      routes['POST /v1/rooms/room_1/messages'] = (201, {'id': 'msg_1'});
      await c.postRoomMessage('room_1', text: 'hi');
      expect(seen.single.$3, {'text': 'hi'});
    });

    test('postRoomMessage refused throws with the server reason', () async {
      routes['POST /v1/rooms/room_1/messages'] = (
        403,
        {
          'error': {'code': 'not_a_member', 'message': 'not a member'},
        },
      );
      await expectLater(
        c.postRoomMessage('room_1', text: 'x'),
        throwsA(predicate((e) => e.toString().contains('not_a_member'))),
      );
    });

    test('answer carries file_ids', () async {
      routes['POST /v1/seat/reply'] = (200, {'ok': true, 'live': false});
      final r = await c.answer(
        'cnv_1',
        text: '给你',
        endTurn: false,
        fileIds: ['file-0193f2a4c5d6e7f8'],
      );
      expect(r.ok, isTrue);
      final body = seen.single.$3;
      expect(body['file_ids'], ['file-0193f2a4c5d6e7f8']);
      expect(body['end_turn'], isFalse);
      expect(body['text'], '给你');
    });
  });
}

// Files go any time (a room post with file_ids, a 1:1 reply with
// file_ids), arrive as file entries, a room in my trash stays there, and
// a dissolved room says so.

import 'dart:typed_data';

import 'package:flutter_chat_types/flutter_chat_types.dart' as types;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openhuman_client/core/files_io.dart';
import 'package:openhuman_client/core/sdk_provider.dart';
import 'package:openhuman_client/core/tasks.dart';
import 'package:openhuman_client/features/chat/chat_controller.dart';
import 'package:openhuman_client/features/chat/message_adapter.dart';
import 'package:openhuman_sdk_dart/openhuman.dart' as oh;

import 'visual/harness.dart';

Future<void> _settle() async {
  for (var i = 0; i < 8; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

oh.OpenHumanEvent _event(String type, String conv, Map<String, dynamic> data) =>
    oh.OpenHumanEvent(
      eventId: 'evt_${DateTime.now().microsecondsSinceEpoch}',
      eventType: type,
      conversationId: conv,
      timestamp: DateTime.now(),
      data: data,
    );

Future<(FakeClient, ProviderContainer)> _open(
  String conv, {
  List<oh.HistoryConversation> trash = const [],
}) async {
  final fake = FakeClient()..trash = trash;
  final c = ProviderContainer(overrides: [
    openHumanClientProvider.overrideWithValue(fake),
    currentHumanProvider.overrideWith(
      (ref) => const oh.HumanSession(id: 'hum_me', displayName: '黄治文'),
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

/// What I sent in this test (the sample history has older lines of mine).
List<types.Message> _mine(ProviderContainer c) => c
    .read(chatControllerProvider)
    .where((m) => m.author.id == 'hum_me' && m.id.startsWith('outgoing_'))
    .toList();

void main() {
  tearDown(FilesIo.clearStored);

  group('a group room', () {
    test('files go with file_ids, and the echo is not drawn twice', () async {
      final (fake, c) = await _open('room_1');
      final ok = await c
          .read(chatControllerProvider.notifier)
          .sendWithFiles('', [_pdf]);
      expect(ok, isTrue);
      expect(fake.uploaded, ['方案.pdf']);
      expect(fake.roomPosts, hasLength(1));
      expect(fake.roomPosts.single.$1, 'room_1');
      expect(fake.roomPosts.single.$2, '');
      expect(fake.roomPosts.single.$3, ['file-up00000001']);
      // No 1:1 reply was used for a room.
      expect(fake.replies, isEmpty);

      final mine = _mine(c);
      expect(mine, hasLength(1));
      expect(mine.single, isA<types.FileMessage>());
      expect(mine.single.status, types.Status.delivered);
      expect(mine.single.metadata?[kEcho], 'msg_room_1');

      // The room's copy comes back to me: nothing new.
      fake.raw.add(_event('message.received', 'room_1', {
        'message_id': 'msg_room_1',
        'attachments': [
          {
            'file_id': 'file-up00000001',
            'filename': '方案.pdf',
            'mime_type': 'application/pdf',
            'size_bytes': 2048,
          },
        ],
      }));
      fake.msgs.add(const oh.MessageReceivedData(
        conversationId: 'room_1',
        messageId: 'msg_room_1',
        senderId: 'hum_me',
        senderType: 'human',
        text: '',
      ));
      await _settle();
      expect(_mine(c), hasLength(1));
    });

    test('not_a_member: the files read as not sent and the room closes',
        () async {
      final (fake, c) = await _open('room_1');
      fake.refuseRoomPost = 'not_a_member';
      final ok = await c
          .read(chatControllerProvider.notifier)
          .sendWithFiles('看看', [_pdf]);
      expect(ok, isFalse);
      for (final m in _mine(c)) {
        expect(m.status, types.Status.error);
        expect(m.metadata?[kFailure], kNotAMember);
      }
      expect(c.read(removedRoomsProvider), contains('room_1'));
    });

    test('a bad attachment reads as a sentence', () async {
      final (fake, c) = await _open('room_1');
      fake.refuseRoomPost = 'bad_attachment';
      await c.read(chatControllerProvider.notifier).sendWithFiles('', [_pdf]);
      final why = _mine(c).single.metadata?[kFailure] as String;
      expect(why, serverNotice('bad_attachment', ''));
      expect(why, isNot(contains('_')));
    });

    test("someone else's files arrive as file entries", () async {
      final (fake, c) = await _open('room_1');
      fake.raw.add(_event('message.received', 'room_1', {
        'message_id': 'msg_f',
        'attachments': [
          {
            'file_id': 'file-0193f2a4c5d6',
            'filename': 'notes.txt',
            'mime_type': 'text/plain',
            'size_bytes': 11,
            'download_path': '/v1/files/file-0193f2a4c5d6/content',
          },
        ],
      }));
      fake.msgs.add(const oh.MessageReceivedData(
        conversationId: 'room_1',
        messageId: 'msg_f',
        senderId: 'hum_lin',
        senderType: 'human',
        senderName: '林',
        text: '记录',
      ));
      await _settle();
      final got = c.read(chatControllerProvider);
      final file = got.whereType<types.FileMessage>().single;
      expect(file.name, 'notes.txt');
      expect(file.uri, storedFileUri('file-0193f2a4c5d6'));
      expect(got.whereType<types.TextMessage>().first.text, '记录');
    });
  });

  group('a 1:1 chat', () {
    test('files go as a reply with file_ids', () async {
      final (fake, c) = await _open('cnv_lin');
      final ok = await c
          .read(chatControllerProvider.notifier)
          .sendWithFiles('给你', [_pdf]);
      expect(ok, isTrue);
      expect(fake.replies, hasLength(1));
      expect(fake.replies.single.$1, 'cnv_lin');
      expect(fake.replies.single.$2, '给你');
      expect(fake.replies.single.$3, ['file-up00000001']);
      expect(fake.roomPosts, isEmpty);
      expect(
        _mine(c).every((m) => m.status == types.Status.delivered),
        isTrue,
      );
    });

    test('a [文件] line arrives as a file entry, not a link', () async {
      final (fake, c) = await _open('cnv_lin');
      fake.msgs.add(const oh.MessageReceivedData(
        conversationId: 'cnv_lin',
        messageId: 'msg_line',
        senderId: 'agt_lin',
        senderType: 'agent',
        text: '报告在这\n[文件] 报告.pdf (816.2 KB) 下载: '
            'https://oh.example/v1/files/file-77aa88bb99cc/content',
      ));
      await _settle();
      final got = c.read(chatControllerProvider);
      final file = got.whereType<types.FileMessage>().single;
      expect(file.name, '报告.pdf');
      expect(file.uri, storedFileUri('file-77aa88bb99cc'));
      expect(file.size, closeTo(816.2 * 1024, 1));
      final text = got.whereType<types.TextMessage>().first.text;
      expect(text, '报告在这');
      expect(text, isNot(contains('下载')));
    });
  });

  group('room.dissolved', () {
    test('the open room says so, closes, and leaves the list once I go',
        () async {
      final (fake, c) = await _open('room_1');
      fake.dissolutions.add(const oh.RoomDissolved(
        roomId: 'room_1',
        roomTitle: '发布评审',
        byId: 'hum_owner',
        byName: '群主',
        notice: '群主已解散群聊「发布评审」',
      ));
      await _settle();

      expect(c.read(dissolvedRoomsProvider), contains('room_1'));
      final sys = c.read(chatControllerProvider).first;
      expect(sys, isA<types.SystemMessage>());
      expect((sys as types.SystemMessage).text, '群主已解散群聊「发布评审」');
      // Still listed while I look at it.
      expect(
        c.read(conversationListProvider).entries.any((e) => e.id == 'room_1'),
        isTrue,
      );
      // Nothing more goes there.
      expect(
        await c
            .read(chatControllerProvider.notifier)
            .sendWithFiles('', [_pdf]),
        isFalse,
      );

      // The same event replayed changes nothing.
      fake.dissolutions.add(const oh.RoomDissolved(
        roomId: 'room_1',
        roomTitle: '发布评审',
        notice: '群主已解散群聊「发布评审」',
        replayed: true,
      ));
      await _settle();
      expect(
        c
            .read(chatControllerProvider)
            .whereType<types.SystemMessage>()
            .length,
        1,
      );

      c.read(activeConversationIdProvider.notifier).state = 'cnv_lin';
      await _settle();
      expect(
        c.read(conversationListProvider).entries.any((e) => e.id == 'room_1'),
        isFalse,
      );
    });

    test('a room I am not looking at leaves the list at once', () async {
      final (fake, c) = await _open('cnv_lin');
      fake.dissolutions.add(const oh.RoomDissolved(
        roomId: 'room_1',
        roomTitle: '发布评审',
        notice: '群主已解散群聊「发布评审」',
      ));
      await _settle();
      expect(
        c.read(conversationListProvider).entries.any((e) => e.id == 'room_1'),
        isFalse,
      );
      // A late message there does not bring it back.
      fake.msgs.add(const oh.MessageReceivedData(
        conversationId: 'room_1',
        messageId: 'msg_late',
        senderId: 'hum_lin',
        senderType: 'human',
        text: '迟到的一句',
      ));
      await _settle();
      expect(
        c.read(conversationListProvider).entries.any((e) => e.id == 'room_1'),
        isFalse,
      );
    });

    test('the notice is not told to the owner who dissolved it', () async {
      final (fake, c) = await _open('cnv_lin');
      final told = <String>[];
      c.listen(roomDissolvedNoticeProvider, (_, n) {
        final t = n.valueOrNull;
        if (t != null) told.add(t);
      }, fireImmediately: true);
      await _settle();
      fake.dissolutions.add(const oh.RoomDissolved(
        roomId: 'room_1',
        roomTitle: '发布评审',
        byId: 'hum_me',
        notice: '群主已解散群聊「发布评审」',
      ));
      fake.dissolutions.add(const oh.RoomDissolved(
        roomId: 'room_9',
        roomTitle: '周会',
        byId: 'hum_owner',
        notice: '群主已解散群聊「周会」',
      ));
      await _settle();
      expect(told, ['群主已解散群聊「周会」']);
    });
  });

  test('a room in my trash is not brought back by a new message', () async {
    final (fake, c) = await _open('cnv_lin', trash: const [
      oh.HistoryConversation(id: 'room_trashed', type: 'group', title: '旧群'),
    ]);
    fake.msgs.add(const oh.MessageReceivedData(
      conversationId: 'room_trashed',
      messageId: 'msg_t',
      senderId: 'hum_lin',
      senderType: 'human',
      text: '还有人吗',
    ));
    // A conversation not in the trash still shows up.
    fake.msgs.add(const oh.MessageReceivedData(
      conversationId: 'cnv_new',
      messageId: 'msg_n',
      senderId: 'agt_new',
      senderType: 'agent',
      text: '你好',
    ));
    await _settle();
    final ids = c.read(conversationListProvider).entries.map((e) => e.id);
    expect(ids, isNot(contains('room_trashed')));
    expect(ids, contains('cnv_new'));
  });
}

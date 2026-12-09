// Files I send show the moment I send them, settle in place, and fail
// visibly: in a conversation (an answer with files) and in the library.

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openhuman_client/app/theme.dart';
import 'package:openhuman_client/core/files_io.dart';
import 'package:openhuman_client/core/sdk_provider.dart';
import 'package:openhuman_client/core/tasks.dart';
import 'package:openhuman_client/features/chat/chat_controller.dart';
import 'package:openhuman_client/features/chat/room_composer.dart';
import 'package:openhuman_client/features/chat/stream/message_stream.dart';
import 'package:openhuman_client/features/files/file_library.dart';
import 'package:openhuman_client/features/files/file_uploads.dart';
import 'package:openhuman_sdk_dart/openhuman.dart' as oh;

import 'visual/harness.dart';

/// The harness client, with answers and uploads held until a test lets
/// them finish.
class _Client extends FakeClient {
  final answers = <Completer<oh.AnswerResult>>[];
  final uploads = <Completer<oh.StoredFileInfo>>[];
  final uploadNames = <String>[];
  final answerFileIds = <List<String>>[];
  final answerEndTurn = <bool>[];

  @override
  Future<oh.AnswerResult> answer(
    String conversationId, {
    String text = '',
    List<oh.ReplyAttachment> attachments = const [],
    bool endTurn = true,
    String? invocationId,
    List<String> fileIds = const [],
    void Function(int sent, int total)? onProgress,
  }) {
    answerFileIds.add(List.of(fileIds));
    answerEndTurn.add(endTurn);
    final c = Completer<oh.AnswerResult>();
    answers.add(c);
    return c.future;
  }

  @override
  Future<oh.StoredFileInfo> uploadFile(
    String filename,
    Uint8List bytes, {
    String purpose = 'user_data',
    String? mime,
    void Function(int sent, int total)? onProgress,
  }) {
    uploadNames.add(filename);
    final c = Completer<oh.StoredFileInfo>();
    uploads.add(c);
    return c.future;
  }
}

ProviderContainer _container(_Client fake) {
  final c = ProviderContainer(overrides: [
    openHumanClientProvider.overrideWithValue(fake),
    currentHumanProvider.overrideWith(
      (ref) => const oh.HumanSession(id: 'hum_me', displayName: '黄治文'),
    ),
    connectionStateProvider
        .overrideWith((ref) => Stream.value(oh.ConnectionState.connected)),
  ]);
  c.read(activeConversationIdProvider.notifier).state = 'cnv_lin';
  return c;
}

final _task = ApiTask(
  api: 'audio.speech',
  expected: 'speak the text',
  wantsFiles: true,
  createdAt: DateTime.now(),
);

final _voice = OutgoingFile(
  name: 'voice.mp3',
  bytes: Uint8List(4096),
  mime: 'audio/mpeg',
);

Future<ProviderContainer> _pumpStream(WidgetTester tester, _Client fake) async {
  tester.view.physicalSize = const Size(900, 1000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final c = _container(fake);
  addTearDown(c.dispose);
  await tester.pumpWidget(UncontrolledProviderScope(
    container: c,
    child: MaterialApp(
      theme: darkTheme,
      home: Scaffold(
        body: Consumer(
          builder: (context, ref, _) => MessageStream(
            messages: ref.watch(chatControllerProvider),
            meId: 'hum_me',
            onRetry: ref.read(chatControllerProvider.notifier).retry,
          ),
        ),
      ),
    ),
  ));
  await tester.pump();
  return c;
}

/// What I sent, as the timeline holds it (the echo would add its own).
int _sent(ProviderContainer c) => c
    .read(chatControllerProvider)
    .where((m) => m.id.startsWith('outgoing_') || m.id.startsWith('msg_echo'))
    .length;

void main() {
  group('a file sent in a conversation', () {
    testWidgets('shows at once as my own bubble, uploading', (tester) async {
      final fake = _Client();
      final c = await _pumpStream(tester, fake);
      unawaited(c.read(chatControllerProvider.notifier).answerTask(
            taskMessageId: 'msg_task',
            task: _task,
            files: [_voice],
          ));
      await tester.pump();
      expect(find.text('voice.mp3'), findsOneWidget);
      expect(find.text('4 KB'), findsOneWidget);
      expect(find.text('上传中…'), findsOneWidget);
      // Still on its way: nothing has come back yet.
      await tester.pump(const Duration(milliseconds: 200));
      expect(fake.answers, hasLength(1));
      expect(find.text('voice.mp3'), findsOneWidget);
    });

    testWidgets('success settles it in place, with no copy from the echo',
        (tester) async {
      final fake = _Client();
      final c = await _pumpStream(tester, fake);
      unawaited(c.read(chatControllerProvider.notifier).answerTask(
            taskMessageId: 'msg_task',
            task: _task,
            files: [_voice],
          ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      // The server echoes my answer back before the request returns.
      fake.msgs.add(const oh.MessageReceivedData(
        conversationId: 'cnv_lin',
        messageId: 'msg_echo',
        senderId: 'hum_me',
        senderType: 'human',
        text: 'file-0193f2a4c5d6e7f8a9b0',
        images: ['https://oh.example/v1/files/file-0193f2a4c5d6e7f8a9b0'],
      ));
      await tester.pump();
      fake.answers.single.complete(const oh.AnswerResult(ok: true, live: true));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      expect(find.text('voice.mp3'), findsOneWidget);
      expect(find.textContaining('录音'), findsNothing);
      expect(find.text('上传中…'), findsNothing);
      expect(find.textContaining('已送达'), findsOneWidget);
      expect(_sent(c), 1);

      // The same echo again changes nothing.
      fake.msgs.add(const oh.MessageReceivedData(
        conversationId: 'cnv_lin',
        messageId: 'msg_echo',
        senderId: 'hum_me',
        senderType: 'human',
        text: 'file-0193f2a4c5d6e7f8a9b0',
      ));
      await tester.pump();
      expect(_sent(c), 1);
    });

    testWidgets('a failed send stays, says 发送失败, and retries in place',
        (tester) async {
      final fake = _Client();
      final c = await _pumpStream(tester, fake);
      unawaited(c.read(chatControllerProvider.notifier).answerTask(
            taskMessageId: 'msg_task',
            task: _task,
            files: [_voice],
          ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      fake.answers.single
          .completeError(const SocketException('Connection reset'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      expect(find.text('voice.mp3'), findsOneWidget);
      expect(find.textContaining('发送失败'), findsOneWidget);
      expect(find.byKey(const ValueKey('message-retry')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('message-retry')));
      await tester.pump();
      expect(find.text('上传中…'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 200));
      expect(fake.answers, hasLength(2));
      fake.answers.last.complete(const oh.AnswerResult(ok: true, live: true));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      expect(find.text('voice.mp3'), findsOneWidget);
      expect(find.textContaining('发送失败'), findsNothing);
      expect(find.textContaining('已送达'), findsOneWidget);
      expect(_sent(c), 1);
    });

    testWidgets('sending the same answer again while it uploads does not '
        'send it twice', (tester) async {
      final fake = _Client();
      final c = await _pumpStream(tester, fake);
      final ctl = c.read(chatControllerProvider.notifier);
      unawaited(ctl.answerTask(
        taskMessageId: 'msg_task',
        task: _task,
        files: [_voice],
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      final again = await ctl.answerTask(
        taskMessageId: 'msg_task',
        task: _task,
        files: [_voice],
      );
      expect(again.state, TaskState.sending);
      await tester.pump(const Duration(milliseconds: 200));
      expect(fake.answers, hasLength(1));
      expect(find.text('voice.mp3'), findsOneWidget);
      fake.answers.single.complete(const oh.AnswerResult(ok: true));
      await tester.pump();
    });
  });

  group('the paperclip', () {
    testWidgets('attaches any file, with no task asking for one',
        (tester) async {
      final old = FilesIo.pick;
      addTearDown(() => FilesIo.pick = old);
      List<String>? asked;
      FilesIo.pick = (ext) async {
        asked = ext;
        return [_voice];
      };
      List<OutgoingFile>? sent;
      await tester.pumpWidget(MaterialApp(
        theme: darkTheme,
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: Composer(
              enabled: true,
              onSend: (_) {},
              fileTypes: const [],
              onSendFiles: (text, files) => sent = files,
            ),
          ),
        ),
      ));
      await tester.tap(find.byKey(const ValueKey('composer-attach')));
      await tester.pump();
      expect(asked, isEmpty);
      expect(find.textContaining('只能发送文字'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('composer-send')));
      await tester.pump();
      expect(sent, hasLength(1));
    });

    testWidgets('holds at most 10 files, and says so', (tester) async {
      final old = FilesIo.pick;
      addTearDown(() => FilesIo.pick = old);
      FilesIo.pick = (ext) async => [
            for (var i = 0; i < 12; i++)
              OutgoingFile(name: 'f$i.txt', bytes: Uint8List(i + 1)),
          ];
      List<OutgoingFile>? sent;
      await tester.pumpWidget(MaterialApp(
        theme: darkTheme,
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: Composer(
              enabled: true,
              onSend: (_) {},
              onSendFiles: (text, files) => sent = files,
            ),
          ),
        ),
      ));
      await tester.tap(find.byKey(const ValueKey('composer-attach')));
      await tester.pump();
      expect(find.text(kTooManyFiles), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
      await tester.tap(find.byKey(const ValueKey('composer-send')));
      await tester.pump();
      expect(sent, hasLength(kMaxFiles));
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('is off where nothing can be sent', (tester) async {
      await tester.pumpWidget(MaterialApp(
        theme: darkTheme,
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: Composer(enabled: true, onSend: (_) {}),
          ),
        ),
      ));
      await tester.tap(find.byKey(const ValueKey('composer-attach')));
      await tester.pump();
      expect(find.textContaining('只能发送文字'), findsNothing);
    });

    testWidgets('opens the picker and sends the file when it can',
        (tester) async {
      final old = FilesIo.pick;
      addTearDown(() => FilesIo.pick = old);
      var picks = 0;
      FilesIo.pick = (ext) async {
        picks++;
        return [_voice];
      };
      List<OutgoingFile>? sent;
      await tester.pumpWidget(MaterialApp(
        theme: darkTheme,
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: Composer(
              enabled: true,
              onSend: (_) {},
              fileTypes: const ['mp3'],
              onSendFiles: (text, files) => sent = files,
            ),
          ),
        ),
      ));
      await tester.tap(find.byKey(const ValueKey('composer-attach')));
      await tester.pump();
      expect(picks, 1);
      // The same file picked twice goes in once.
      await tester.tap(find.byKey(const ValueKey('composer-attach')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('composer-send')));
      await tester.pump();
      expect(sent, hasLength(1));
      expect(sent!.single.name, 'voice.mp3');
    });
  });

  group('files sent any time (no task)', () {
    testWidgets('1:1: uploaded, then replied with file_ids into the open '
        'turn; a retry reuses the upload', (tester) async {
      final fake = _Client();
      final c = await _pumpStream(tester, fake);
      final ctl = c.read(chatControllerProvider.notifier);
      final done = ctl.sendWithFiles('看这个', [_voice]);
      await tester.pump();
      expect(find.text('voice.mp3'), findsOneWidget);
      expect(find.text('看这个'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 200));
      fake.uploads.single.complete(const oh.StoredFileInfo(
        id: 'file-aaaaaaaaaaaa',
        filename: 'voice.mp3',
        bytes: 4096,
      ));
      await tester.pump();
      expect(fake.answerFileIds.single, ['file-aaaaaaaaaaaa']);
      expect(fake.answerEndTurn.single, isFalse);
      fake.answers.single
          .completeError(const SocketException('Connection reset'));
      await tester.pump();
      expect(await done, isFalse);
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.textContaining('发送失败'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('message-retry')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      // Not uploaded again.
      expect(fake.uploadNames, ['voice.mp3']);
      expect(fake.answerFileIds, hasLength(2));
      expect(fake.answerFileIds.last, ['file-aaaaaaaaaaaa']);
      fake.answers.last.complete(const oh.AnswerResult(ok: true, live: true));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.textContaining('发送失败'), findsNothing);
      expect(find.textContaining('已送达'), findsOneWidget);

      // The echo, its file as a [文件] line, draws nothing new.
      fake.msgs.add(const oh.MessageReceivedData(
        conversationId: 'cnv_lin',
        messageId: 'msg_echo',
        senderId: 'hum_me',
        senderType: 'human',
        text: '看这个\n[文件] voice.mp3 (4.0 KB) 下载: '
            'https://oh.example/v1/files/file-aaaaaaaaaaaa/content',
      ));
      await tester.pump();
      expect(_sent(c), 2);
      expect(find.text('voice.mp3'), findsOneWidget);
    });
  });

  group('the file library', () {
    Future<_Client> pumpLibrary(WidgetTester tester) async {
      tester.view.physicalSize = const Size(900, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final fake = _Client();
      final c = _container(fake);
      addTearDown(c.dispose);
      final old = FilesIo.pick;
      addTearDown(() => FilesIo.pick = old);
      FilesIo.pick = (ext) async => [
            OutgoingFile(
              name: '合同扫描.pdf',
              bytes: Uint8List(835584),
              mime: 'application/pdf',
            ),
          ];
      await tester.pumpWidget(UncontrolledProviderScope(
        container: c,
        child: MaterialApp(
          theme: darkTheme,
          home: const Scaffold(body: FileLibrarySheet()),
        ),
      ));
      await tester.pumpAndSettle();
      return fake;
    }

    testWidgets('an upload shows at once, is not sent twice, and lands '
        'in the list the moment it is stored', (tester) async {
      final fake = await pumpLibrary(tester);
      await tester.tap(find.byKey(const ValueKey('files-upload')));
      await tester.pump();
      expect(find.text('合同扫描.pdf'), findsOneWidget);
      expect(find.textContaining('上传中…'), findsOneWidget);

      // Picking the same file again while it uploads does not send it.
      await tester.tap(find.byKey(const ValueKey('files-upload')));
      await tester.pump();
      expect(fake.uploadNames, ['合同扫描.pdf']);
      expect(find.textContaining('正在上传'), findsOneWidget);

      fake.uploads.single.complete(oh.StoredFileInfo(
        id: 'file-new',
        filename: '合同扫描.pdf',
        bytes: 835584,
        mime: 'application/pdf',
        purpose: 'user_data',
        createdAt: DateTime.now(),
      ));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      // Shown as a stored file right away, though the refetched list
      // (the sample library) does not have it.
      expect(find.byKey(const ValueKey('file-row-file-new')), findsOneWidget);
      expect(find.textContaining('上传中…'), findsNothing);
      expect(find.text('合同扫描.pdf'), findsOneWidget);
      expect(find.text('海边日落.png'), findsOneWidget);
    });

    testWidgets('a failed upload says so and retries', (tester) async {
      final fake = await pumpLibrary(tester);
      await tester.tap(find.byKey(const ValueKey('files-upload')));
      await tester.pump();
      fake.uploads.single.completeError(const SocketException('reset'));
      await tester.pump();
      expect(find.textContaining('上传失败'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('upload-retry')));
      await tester.pump();
      expect(fake.uploadNames, hasLength(2));
      expect(find.textContaining('上传中…'), findsOneWidget);
      fake.uploads.last.complete(oh.StoredFileInfo(
        id: 'file-new',
        filename: '合同扫描.pdf',
        bytes: 835584,
      ));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.byKey(const ValueKey('file-row-file-new')), findsOneWidget);
    });

    test('merging keeps one row per file, uploads first', () {
      final a = oh.StoredFileInfo(id: 'a', filename: 'a', bytes: 1);
      final b = oh.StoredFileInfo(id: 'b', filename: 'b', bytes: 1);
      expect(mergeUploaded([a], [b, a]).map((f) => f.id), ['b', 'a']);
      expect(mergeUploaded(null, [b]).map((f) => f.id), ['b']);
      expect(uploadKey('x', 1), isNot(uploadKey('x', 2)));
    });
  });
}

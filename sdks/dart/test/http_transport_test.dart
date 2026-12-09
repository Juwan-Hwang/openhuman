// The SDK's REST calls go through one platform-neutral exchange. On the
// web build `dart:io` does not exist; a direct `HttpClient` use anywhere in
// the shared code made every history/list call throw there ("无法加载").
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:openhuman_sdk_dart/src/http_transport.dart';
import 'package:test/test.dart';

void main() {
  test('no shared SDK source imports dart:io (web builds must compile)', () {
    final offenders = Directory('lib')
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.dart'))
        .where((f) => !f.path.endsWith('_io.dart'))
        .where((f) => f.readAsStringSync().contains("import 'dart:io'"))
        .map((f) => f.path)
        .toList();
    expect(offenders, isEmpty);
  });

  group('httpExchange (native)', () {
    late HttpServer server;
    final seen = <String, String>{};

    setUp(() async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        seen['method'] = req.method;
        seen['auth'] = req.headers.value('authorization') ?? '';
        final body = await utf8.decoder.bind(req).join();
        seen['body'] = body;
        req.response.statusCode = req.uri.path == '/missing' ? 404 : 200;
        req.response.write('{"ok":true}');
        await req.response.close();
      });
    });
    tearDown(() => server.close(force: true));

    Uri at(String p) => Uri.parse('http://127.0.0.1:${server.port}$p');

    test('sends method, headers and body; returns status and bytes', () async {
      final r = await httpExchange(
        'POST',
        at('/x'),
        headers: {'Authorization': 'Bearer k'},
        body: Uint8List.fromList(utf8.encode('hi')),
        timeout: const Duration(seconds: 5),
      );
      expect(r.$1, 200);
      expect(utf8.decode(r.$2), '{"ok":true}');
      expect(seen, {'method': 'POST', 'auth': 'Bearer k', 'body': 'hi'});
    });

    test('an error status is returned, not thrown', () async {
      final r = await httpExchange(
        'GET',
        at('/missing'),
        timeout: const Duration(seconds: 5),
      );
      expect(r.$1, 404);
    });

    test('upload progress reaches the whole body', () async {
      final calls = <int>[];
      await httpExchange(
        'PUT',
        at('/u'),
        body: Uint8List(200 * 1024),
        timeout: const Duration(seconds: 5),
        onProgress: (s, t) => calls.add(s),
      );
      expect(calls.first, 0);
      expect(calls.last, 200 * 1024);
    });
  });
}

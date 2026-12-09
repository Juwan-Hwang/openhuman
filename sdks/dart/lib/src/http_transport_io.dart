import 'dart:io';
import 'dart:typed_data';

/// Native platforms: `dart:io`'s `HttpClient`, as before.
Future<(int, Uint8List)> httpExchange(
  String method,
  Uri uri, {
  Map<String, String> headers = const {},
  Uint8List? body,
  required Duration timeout,
  void Function(int sent, int total)? onProgress,
}) async {
  final client = HttpClient();
  try {
    final request = await client.openUrl(method, uri).timeout(timeout);
    headers.forEach(request.headers.set);
    if (body != null) {
      if (onProgress == null) {
        request.add(body);
      } else {
        // In slices, flushed one at a time, so the caller can show how far
        // the upload got.
        request.contentLength = body.length;
        const slice = 64 * 1024;
        onProgress(0, body.length);
        for (var i = 0; i < body.length; i += slice) {
          final end = i + slice < body.length ? i + slice : body.length;
          request.add(Uint8List.sublistView(body, i, end));
          await request.flush().timeout(timeout);
          onProgress(end, body.length);
        }
      }
    }
    final response = await request.close().timeout(timeout);
    final out = BytesBuilder(copy: false);
    await for (final chunk in response.timeout(timeout)) {
      out.add(chunk);
    }
    return (response.statusCode, out.takeBytes());
  } finally {
    client.close(force: true);
  }
}

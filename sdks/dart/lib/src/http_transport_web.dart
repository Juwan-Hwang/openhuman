import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

/// Browsers: `XMLHttpRequest` (it reports upload progress, which `fetch`
/// does not). The web console is served from the server's own origin
/// (deploy/nginx), so these are same-origin requests and need no CORS.
Future<(int, Uint8List)> httpExchange(
  String method,
  Uri uri, {
  Map<String, String> headers = const {},
  Uint8List? body,
  required Duration timeout,
  void Function(int sent, int total)? onProgress,
}) {
  final done = Completer<(int, Uint8List)>();
  final xhr = web.XMLHttpRequest();
  xhr.open(method, uri.toString());
  xhr.responseType = 'arraybuffer';
  headers.forEach((k, v) => xhr.setRequestHeader(k, v));
  if (onProgress != null && body != null) {
    final total = body.length;
    onProgress(0, total);
    xhr.upload.onprogress = ((web.ProgressEvent e) {
      onProgress(e.loaded.clamp(0, total), total);
    }).toJS;
  }
  xhr.onload = ((web.Event _) {
    final r = xhr.response;
    final bytes = r == null
        ? Uint8List(0)
        : (r as JSArrayBuffer).toDart.asUint8List();
    if (!done.isCompleted) done.complete((xhr.status, bytes));
  }).toJS;
  xhr.onerror = ((web.Event _) {
    if (!done.isCompleted) {
      done.completeError(
        StateError('$method $uri failed: network error (CORS or offline)'),
      );
    }
  }).toJS;
  if (body == null) {
    xhr.send();
  } else {
    xhr.send(body.toJS);
  }
  return done.future.timeout(
    timeout,
    onTimeout: () {
      xhr.abort();
      throw TimeoutException('$method $uri timed out', timeout);
    },
  );
}

/// One HTTP exchange for the SDK's REST calls (history, files, rename,
/// invites...), on any platform.
///
/// The SDK used `dart:io`'s `HttpClient` directly, which does not exist in
/// a browser: on the web build every REST call threw, so the console showed
/// "无法加载" for the conversation list and history while the WebSocket
/// (which already had a conditional import) worked. The exchange now goes
/// through `HttpClient` on native platforms and `XMLHttpRequest` in the
/// browser, chosen at compile time.
library;

import 'dart:typed_data';

import 'http_transport_stub.dart'
    if (dart.library.io) 'http_transport_io.dart'
    if (dart.library.js_interop) 'http_transport_web.dart'
    as impl;

/// An HTTP request that came back with an error status, or failed.
///
/// Platform-neutral stand-in for `dart:io`'s `HttpException`.
class OpenHumanHttpException implements Exception {
  const OpenHumanHttpException(this.message, {this.uri});

  /// What failed, including the status and the server's text.
  final String message;

  /// The request's URL, when known.
  final Uri? uri;

  @override
  String toString() =>
      'OpenHumanHttpException: $message${uri == null ? '' : ', uri = $uri'}';
}

/// Send [method] to [uri] with [headers] and an optional [body]; returns
/// the status code and the response bytes. Throws on a network failure or
/// when [timeout] passes. [onProgress] reports upload progress where the
/// platform can tell it.
Future<(int, Uint8List)> httpExchange(
  String method,
  Uri uri, {
  Map<String, String> headers = const {},
  Uint8List? body,
  required Duration timeout,
  void Function(int sent, int total)? onProgress,
}) => impl.httpExchange(
  method,
  uri,
  headers: headers,
  body: body,
  timeout: timeout,
  onProgress: onProgress,
);

import 'dart:typed_data';

/// Neither `dart:io` nor `dart:js_interop`: no HTTP available.
Future<(int, Uint8List)> httpExchange(
  String method,
  Uri uri, {
  Map<String, String> headers = const {},
  Uint8List? body,
  required Duration timeout,
  void Function(int sent, int total)? onProgress,
}) => throw UnsupportedError('No HTTP client on this platform');

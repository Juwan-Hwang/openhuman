/// What went wrong, in plain words for the screen. Raw exception text
/// ("TimeoutException after 0:00:30.000000: Future not completed") never
/// reaches the UI: a stalled or dropped link reads as such, a reason the
/// server gave is kept, anything else is a calm general line.
library;

import 'dart:async';
import 'dart:convert';

const kSlowNetwork = '网络太慢，没加载出来';
const kNoNetwork = '连不上服务器，请检查网络';
const kSomethingWrong = '出了点问题，请稍后再试';

String plainError(Object e) {
  if (e is TimeoutException) return kSlowNetwork;
  final t = e.toString();
  if (t.contains('Timeout')) return kSlowNetwork;
  if (t.contains('SocketException') ||
      t.contains('Connection refused') ||
      t.contains('Connection closed') ||
      t.contains('Connection reset') ||
      t.contains('Failed host lookup') ||
      t.contains('HandshakeException') ||
      t.contains('before connect')) {
    return kNoNetwork;
  }
  // The server's own reason, when it sent one in its error body.
  final at = t.indexOf('{');
  if (at >= 0) {
    try {
      final j = jsonDecode(t.substring(at));
      final m = j is Map && j['error'] is Map ? j['error']['message'] : null;
      if (m is String && m.trim().isNotEmpty) return m;
    } catch (_) {}
  }
  // Our own words thrown as StateError('操作未完成') and the like.
  final bare =
      t.replaceFirst(RegExp(r'^(Bad state|[A-Za-z]*(Error|Exception)):\s*'), '').trim();
  if (bare.isNotEmpty && RegExp(r'[\u4e00-\u9fff]').hasMatch(bare) &&
      !RegExp(r'[A-Za-z]{4,}').hasMatch(bare)) {
    return bare;
  }
  return kSomethingWrong;
}

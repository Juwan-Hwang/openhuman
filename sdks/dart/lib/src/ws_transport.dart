/// The socket under [OpenHumanConnection], behind a small seam.
///
/// The connection logic (one loop, backoff, handshake deadline) does not
/// care what carries the frames, so tests hand it a fake and the app gets
/// a real WebSocket. On dart:io the real one also pings: a socket that
/// stops answering is closed and replaced instead of sitting there
/// looking connected.
library;

import 'package:web_socket_channel/web_socket_channel.dart';

import 'ws_connect_stub.dart' if (dart.library.io) 'ws_connect_io.dart'
    as platform;

/// One open (or opening) socket.
abstract class WsTransport {
  /// Frames from the server. Completes when the socket closes.
  Stream<dynamic> get stream;

  /// Send one text frame.
  void add(String frame);

  /// Close without waiting on the far side.
  Future<void> close();

  /// Close code the socket ended with, when known (1006 = dropped).
  int? get closeCode;

  /// Close reason the socket ended with, when known.
  String? get closeReason;
}

/// Opens a socket to [uri].
typedef WsConnector = WsTransport Function(Uri uri);

/// The real socket: a [WebSocketChannel], pinging on dart:io.
WsTransport connectWebSocket(Uri uri) =>
    _ChannelTransport(platform.openChannel(uri));

class _ChannelTransport implements WsTransport {
  _ChannelTransport(this._channel);

  final WebSocketChannel _channel;

  @override
  Stream<dynamic> get stream => _channel.stream;

  @override
  void add(String frame) => _channel.sink.add(frame);

  @override
  Future<void> close() => _channel.sink.close();

  @override
  int? get closeCode => _channel.closeCode;

  @override
  String? get closeReason => _channel.closeReason;
}

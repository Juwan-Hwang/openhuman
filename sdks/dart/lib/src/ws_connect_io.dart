import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

/// How often the client pings. A pong that does not come back within one
/// interval closes the socket, so a connection the network silently lost
/// (phone asleep, proxy gone) is noticed within ~2 intervals instead of
/// never.
const Duration clientPingInterval = Duration(seconds: 20);

/// How long the TCP/TLS/upgrade may take before the attempt fails.
const Duration clientConnectTimeout = Duration(seconds: 20);

WebSocketChannel openChannel(Uri uri) => IOWebSocketChannel.connect(
      uri,
      pingInterval: clientPingInterval,
      connectTimeout: clientConnectTimeout,
    );

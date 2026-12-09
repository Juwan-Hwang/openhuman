import 'package:web_socket_channel/web_socket_channel.dart';

/// Browsers ping on their own; nothing to configure here.
WebSocketChannel openChannel(Uri uri) => WebSocketChannel.connect(uri);

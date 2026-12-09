// Whoever hears `session.connected` on rawEvents can already read
// currentHuman: the session is set before the raw event goes out.

import 'dart:async';
import 'dart:convert';

import 'package:openhuman_sdk_dart/openhuman.dart';
import 'package:test/test.dart';

class _Socket implements WsTransport {
  final _in = StreamController<dynamic>();
  @override
  Stream<dynamic> get stream => _in.stream;
  @override
  void add(String frame) {}
  @override
  Future<void> close() async {
    if (!_in.isClosed) await _in.close();
  }

  @override
  int? closeCode;
  @override
  String? closeReason;
}

void main() {
  test('currentHuman is set when the raw session.connected is heard',
      () async {
    final socket = _Socket();
    final client = OpenHumanClient(
      connection: OpenHumanConnection(connector: (_) => socket),
    );
    addTearDown(client.dispose);
    final seen = <String?>[];
    client.rawEvents
        .where((e) => e.eventType == 'session.connected')
        .listen((_) => seen.add(client.currentHuman?.id));
    await client.connect('ws://h/ws', 'ohk_a');
    socket._in.add(jsonEncode({
      'event_id': 'evt_1',
      'event_type': 'session.connected',
      'conversation_id': 'hum_hark',
      'timestamp': DateTime.now().toIso8601String(),
      'data': {'human_id': 'hum_hark', 'display_name': 'Desktop'},
    }));
    for (var i = 0; i < 10; i++) {
      await Future<void>.delayed(Duration.zero);
    }
    expect(seen, ['hum_hark']);
    expect(client.currentHuman?.displayName, 'Desktop');
  });
}

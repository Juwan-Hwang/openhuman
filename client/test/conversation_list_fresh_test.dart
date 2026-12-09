// A fresh load keeps every conversation the server lists, whatever the
// shape of its fields (formatted dates, null last_message_at, the human
// listed before the agent).

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openhuman_client/core/sdk_provider.dart';
import 'package:openhuman_sdk_dart/openhuman.dart' as oh;

import 'visual/harness.dart';

const _wb = 'agt_01a2502bfbb0776287554db13e52a9f3';

Map<String, dynamic> _row(String id, String? at, {String type = 'agent_human'}) => {
      'id': id,
      'type': type,
      'title': type == 'group' ? 'work' : null,
      'member_count': 2,
      'agent_id': type == 'group' ? null : _wb,
      'agent_name': type == 'group' ? null : 'WorkBuddy',
      'human_id': type == 'group' ? null : 'hum_hark',
      'last_message_at': at,
      'created_at': at ?? 'Mon 2026-12-01 10:00 AM CST (UTC+08:00)',
    };

final _six = [
  _row('cnv_01a2590b83f17380a2c63bc24eb07769',
      'Wed 2026-12-09 12:24 PM CST (UTC+08:00)'),
  _row('room_01a254cb2efe75b2a0635e66ea626a9d',
      'Wed 2026-12-09 12:13 PM CST (UTC+08:00)',
      type: 'group'),
  _row('cnv_01a254cd3b4e7af08b657a3fa9501257', '2026-12-08T08:38:56.282263+00:00'),
  _row('cnv_01a254a024437e01aafea82ff4b26ddf', '2026-12-08T08:20:00+00:00'),
  _row('cnv_01a2502d83527ca089149fb23b57e731', null),
  _row('cnv_01a2502c849e71e2ba603d9595285570', '2026-12-01T03:00:00+00:00'),
];

class _SixClient extends FakeClient {
  @override
  Future<List<oh.HistoryConversation>> fetchConversations({
    int limit = 50,
  }) async =>
      [for (final r in _six) oh.HistoryConversation.fromJson(r)];

  @override
  Future<List<oh.HistoryMessage>> fetchMessages(
    String conversationId, {
    int limit = 100,
  }) async =>
      const [];
}

void main() {
  test('all six listed conversations reach the sidebar list', () async {
    final c = ProviderContainer(overrides: [
      openHumanClientProvider.overrideWithValue(_SixClient()),
    ]);
    addTearDown(c.dispose);
    await c.read(conversationListProvider.notifier).retry();
    for (var i = 0; i < 5; i++) {
      await Future<void>.delayed(Duration.zero);
    }
    final ids = c.read(conversationListProvider).entries.map((e) => e.id);
    expect(ids, containsAll([for (final r in _six) r['id']]));
    expect(ids.length, 6);
  });
}

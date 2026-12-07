import 'package:flutter_chat_types/flutter_chat_types.dart' as types;
import 'package:flutter_test/flutter_test.dart';
import 'package:openhuman_client/features/chat/stream/message_stream.dart';
import 'package:openhuman_client/features/chat/stream/rich_text.dart';

types.TextMessage _m(String id, String who, DateTime t) => types.TextMessage(
      id: id,
      author: types.User(id: who),
      text: id,
      createdAt: t.millisecondsSinceEpoch,
    );

void main() {
  group('parseBlocks', () {
    test('fenced code keeps its language and body', () {
      final b = parseBlocks('看这里：\n```diff\n-a\n+b\n```\n好了');
      expect(b.length, 3);
      expect(b[1], isA<CodeBlock>());
      expect((b[1] as CodeBlock).lang, 'diff');
      expect((b[1] as CodeBlock).code, '-a\n+b');
    });

    test('an unclosed fence still renders its body as code', () {
      final b = parseBlocks('```\nx = 1');
      expect((b.single as CodeBlock).code, 'x = 1');
    });

    test('ordered and bullet lists split apart', () {
      final b = parseBlocks('1. 甲\n2. 乙\n- 丙');
      expect(b.length, 2);
      expect((b[0] as ListBlock).ordered, isTrue);
      expect((b[0] as ListBlock).items, ['甲', '乙']);
      expect((b[1] as ListBlock).ordered, isFalse);
    });

    test('blank lines separate paragraphs, single breaks do not', () {
      final b = parseBlocks('一\n二\n\n三');
      expect(b.length, 2);
      expect((b[0] as ParaBlock).text, '一\n二');
    });
  });

  group('buildItems', () {
    final t0 = DateTime(2026, 11, 4, 10);

    test('same author within the window folds into one turn', () {
      final rows = buildItems([
        _m('c', 'a', t0.add(const Duration(minutes: 2))),
        _m('b', 'a', t0.add(const Duration(minutes: 1))),
        _m('a', 'a', t0),
      ]);
      expect(rows.map((r) => r.head), [false, false, true]);
    });

    test('a new speaker or a long pause starts a turn', () {
      final rows = buildItems([
        _m('c', 'a', t0.add(const Duration(minutes: 30))),
        _m('b', 'h', t0.add(const Duration(minutes: 1))),
        _m('a', 'a', t0),
      ]);
      expect(rows.map((r) => r.head), [true, true, true]);
    });

    test('an empty message is left out of the stream', () {
      final rows = buildItems([
        _m('b', 'a', t0.add(const Duration(minutes: 1))),
        types.TextMessage(
          id: 'empty',
          author: const types.User(id: 'a'),
          text: '  ',
          createdAt: t0.millisecondsSinceEpoch,
        ),
      ]);
      expect(rows.map((r) => r.id), ['b']);
    });

    test('a new calendar day breaks the stream', () {
      final rows = buildItems([
        _m('b', 'a', t0.add(const Duration(days: 1))),
        _m('a', 'a', t0),
      ]);
      expect(rows.map((r) => r.dayBreak), [true, true]);
    });

    test('files fold into the message they came with', () {
      final text = _m('a', 'x', t0);
      final img = types.ImageMessage(
        id: 'a-img0',
        author: const types.User(id: 'x'),
        uri: 'https://example.com/a.png',
        name: '图片 1',
        size: 0,
        createdAt: t0.millisecondsSinceEpoch,
      );
      final items = buildItems([img, text]);
      expect(items.length, 1);
      expect(items.single.text?.id, 'a');
      expect(items.single.files.single.id, 'a-img0');
    });

    test('a task stands alone and is answered once I reply', () {
      final task = types.TextMessage(
        id: 't',
        author: const types.User(id: 'x'),
        text: '画一只猫',
        createdAt: t0.millisecondsSinceEpoch,
        metadata: const {
          'request': {'kind': 'api', 'api': 'images.generations'},
        },
      );
      final mine = _m('r', 'me', t0.add(const Duration(seconds: 30)));
      final before = _m('p', 'x', t0.subtract(const Duration(seconds: 30)));
      final items = buildItems([mine, task, before], meId: 'me');
      expect(items.map((i) => i.head), [true, true, true]);
      expect(items[1].task, isNotNull);
      expect(items[1].answered, isTrue);
    });

    test('the clock and day marker follow Beijing time', () {
      // 17:30 UTC is 01:30 the next day in Beijing.
      final ms = DateTime.utc(2026, 11, 4, 17, 30).millisecondsSinceEpoch;
      final t = beijing(ms);
      expect(hm(t), '01:30');
      expect(t.day, 5);
    });
  });

  test('dayLabel speaks Chinese', () {
    final now = DateTime(2026, 11, 4, 12);
    expect(dayLabel(DateTime(2026, 11, 4, 1), now), '今天');
    expect(dayLabel(DateTime(2026, 11, 3, 23), now), '昨天');
    expect(dayLabel(DateTime(2026, 2, 1), now), '2 月 1 日');
    expect(dayLabel(DateTime(2025, 2, 1), now), '2025 年 2 月 1 日');
  });
}

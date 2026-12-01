import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openhuman_client/core/identity.dart';
import 'package:openhuman_client/core/people.dart';
import 'package:openhuman_client/widgets/avatar.dart';
import 'package:openhuman_sdk_dart/openhuman.dart' as oh;

void main() {
  tearDown(People.instance.clear);

  test('People: live faces by id, unique names only, never me by name', () {
    final p = People.instance;
    p.resolve = (u) => u == null ? null : (u.startsWith('/') ? 'https://s$u' : u);
    p.put('hum_me', name: 'Me', me: true);
    p.put('hum_a', name: 'Ann', avatarUrl: '/v1/avatars/file-1');
    expect(p.byId('hum_a')!.avatarUrl, 'https://s/v1/avatars/file-1');
    expect(p.byName('Ann')!.name, 'Ann');
    expect(p.byName('Me'), isNull, reason: 'a caller sharing my name is not me');
    p.absorbMembers([
      {'participant_id': 'hum_b', 'display_name': 'Ann'},
    ]);
    expect(p.byName('Ann'), isNull, reason: 'two people share the name');
    expect(p.nameFor('hum_b', 'x'), 'Ann');
    expect(p.nameFor('hum_zz', 'fallback'), 'fallback');
    expect(p.put('hum_a', name: 'Ann', avatarUrl: '/v1/avatars/file-1'), isFalse);
  });

  testWidgets('PersonAvatar redraws when that person renames themselves',
      (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Center(child: PersonAvatar(id: 'hum_x', name: 'Old Name')),
      ),
    );
    expect(find.text(initialsOf('Old Name')), findsOneWidget);

    People.instance.put('hum_x', name: 'Bo Li');
    await tester.pump();
    expect(find.text(initialsOf('Bo Li')), findsOneWidget);
    expect(find.text(initialsOf('Old Name')), findsNothing);
  });

  testWidgets('no picture → the generated initials face, same as before',
      (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Center(child: PersonAvatar(id: 'hum_y', name: 'Yan Wu')),
      ),
    );
    expect(find.byType(Image), findsNothing);
    expect(find.text(initialsOf('Yan Wu')), findsOneWidget);
  });

  test('errorReason pulls the server message out of a failed request', () {
    final e = Exception(
      'PATCH /v1/me failed with 400: {"error":{"code":"display_name_too_long","message":"display_name is at most 40 characters."}}',
    );
    expect(oh.errorReason(e), 'display_name is at most 40 characters.');
    expect(oh.errorReason(StateError('x')), contains('x'));
  });

  test('HumanProfile parses /v1/me and profile.updated payloads', () {
    final a = oh.HumanProfile.fromJson({
      'id': 'hum_1',
      'display_name': '小明',
      'avatar_url': null,
      'title': '设计',
    });
    expect(a.displayName, '小明');
    expect(a.avatarUrl, isNull);
    expect(a.title, '设计');
    final b = oh.HumanProfile.fromJson({
      'human_id': 'hum_2',
      'display_name': 'B',
      'avatar_url': '/v1/avatars/file-2',
    });
    expect(b.id, 'hum_2');
    expect(b.avatarUrl, '/v1/avatars/file-2');
  });
}

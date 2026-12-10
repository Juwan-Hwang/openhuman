// BUG-07: Claude Code 2.1.337 pointed at an OpenHuman seat warned on every
// start: Model "openhuman-human" isn't recognized · context assumed to be
// 1m tokens. It learns context windows only for its own model ids, so the
// seat's exports now give it the window itself.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:openhuman_client/features/chat/share_sheet.dart';

void main() {
  test('the copied exports set up Claude Code with the seat\'s window', () {
    final env = shellEnvFor(
      baseUrl: 'https://seat.example.com/v1',
      apiKey: 'ohk_test',
      modelName: 'openhuman-human',
    );
    expect(
      env,
      contains("export OPENAI_BASE_URL='https://seat.example.com/v1'"),
    );
    expect(
      env,
      contains("export ANTHROPIC_BASE_URL='https://seat.example.com'"),
    );
    expect(env, contains("export ANTHROPIC_API_KEY='ohk_test'"));
    expect(env, contains("export ANTHROPIC_MODEL='openhuman-human'"));
    expect(env, contains('export CLAUDE_CODE_MAX_CONTEXT_TOKENS=1000000'));
  });

  test('the window follows the server when it is set', () {
    final env = shellEnvFor(
      baseUrl: 'http://127.0.0.1:8080/v1/',
      apiKey: 'k',
      modelName: 'huang-zhiwen',
      contextWindow: 200000,
    );
    expect(env, contains('CLAUDE_CODE_MAX_CONTEXT_TOKENS=200000'));
    expect(env, contains("ANTHROPIC_MODEL='huang-zhiwen'"));
    // A trailing slash does not leave Claude Code at ".../v1/".
    expect(env, contains("ANTHROPIC_BASE_URL='http://127.0.0.1:8080'"));
  });

  test('a renamed model is pasted into a shell as text, never run', () async {
    // The model name is the person's own and can be anything.
    const name = r'''it's "$(touch pwned)" `id` $HOME''';
    final dir = await Directory.systemTemp.createTemp('oh_env_');
    addTearDown(() => dir.delete(recursive: true));
    final script =
        '${shellEnvFor(baseUrl: 'http://127.0.0.1:8080/v1', apiKey: 'ohk_x', modelName: name)}\nprintf %s "\$ANTHROPIC_MODEL"';
    final r = await Process.run('sh', [
      '-c',
      script,
    ], workingDirectory: dir.path);
    expect(r.exitCode, 0, reason: '${r.stderr}');
    expect(r.stdout, name);
    expect(File('${dir.path}/pwned').existsSync(), isFalse);
  }, testOn: 'linux || mac-os');
}

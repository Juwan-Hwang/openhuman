# Changelog

All notable changes to OpenHuman (server, client, Dart SDK and the
`oh-seat` CLI) are documented in this file. The Dart SDK keeps its own
detailed log in [`sdks/dart/CHANGELOG.md`](sdks/dart/CHANGELOG.md).

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).
Client releases are tagged `client-vX.Y.Z`.

## [Unreleased]

## [0.3.0] - 2026-12-14

Every component moves to 0.3.0: client `0.3.0+13`, server, Dart SDK and
`oh-seat`.

### Fixed

- **Linux client opened a blank window** (BUG-01). tray_manager has no
  `setToolTip` on Linux; the `MissingPluginException` aborted `main()`
  before `runApp`. The hover text is now set only where the plugin has
  one, and if the tray cannot be set up at all, closing the window quits
  instead of hiding it with no way back.
- **Web client never got past loading** (BUG-02). The Dart SDK used
  `dart:io`'s `HttpClient` for every REST call. Requests now go through a
  transport picked at compile time: `HttpClient` on native platforms,
  `XMLHttpRequest` (with upload progress) in the browser. REST errors are
  `OpenHumanHttpException` on every platform.
- **Caller tools' side calls reached the person as phantom
  conversations** (BUG-03). Claude Code's session-title call and Codex's
  thread-title call were delivered as a second conversation, which the
  client opened first. The server now answers titles, input suggestions
  and WebFetch page calls itself, deterministically and with no model;
  nothing reaches the person. Any other side call (a summary, a commit
  message, a one-shot request for JSON) is still delivered to the person,
  in its own conversation, and is never answered with made-up text.
- **Responses → Chat adapter dropped `text.format`** (BUG-04), so a
  Responses caller's structured-output contract was lost.
- **Unread badge stayed on an open, answered conversation** (BUG-05).
  Whatever opens a conversation now marks it read, and replying clears it.
- **Messages → Chat adapter dropped `output_config.format`** (BUG-06), so
  Claude Code's title came back as plain text instead of JSON.
- **Claude Code warned `Model "…" isn't recognized` on every start**
  (BUG-07). The seat's 复制环境变量 now also exports `ANTHROPIC_BASE_URL`,
  `ANTHROPIC_API_KEY`, `ANTHROPIC_MODEL` and
  `CLAUDE_CODE_MAX_CONTEXT_TOKENS`. Every value is single-quoted, so a
  renamed model name is pasted into a shell as text and never run.
- **My own sent reply was invisible for its first frames** (BUG-08). It
  faded in from opacity 0 after the composer had already cleared; my own
  messages no longer fade in.
- **Switching caller kept the previous caller's tool cards** (BUG-09):
  open form, typed input and result, under the new caller's tool name, so
  执行 could send one person's input to another person's tool. Each card
  is now keyed by caller, conversation and tool.

### Changed

- Server: `sqlx` 0.7 → 0.8.6. sqlx-postgres 0.7.4 no longer compiles on
  current stable Rust (1.100: never-type inference change, rust#148922),
  which broke the PostgreSQL CI job. 0.8.6 also clears
  [RUSTSEC-2024-0363](https://rustsec.org/advisories/RUSTSEC-2024-0363).
- Server source is `cargo fmt`-clean again (CI checks it).

## [0.1.2] - 2026-12-09

First client release since 0.1.1 (the 0.1.2–0.1.10 builds in between
were drafts).

## [0.1.1] - 2026-11-07

## [0.1.0] - 2026-11-07

[Unreleased]: https://github.com/Juwan-Hwang/openhuman/compare/client-v0.3.0...HEAD
[0.3.0]: https://github.com/Juwan-Hwang/openhuman/compare/client-v0.1.2...client-v0.3.0
[0.1.2]: https://github.com/Juwan-Hwang/openhuman/compare/client-v0.1.1...client-v0.1.2
[0.1.1]: https://github.com/Juwan-Hwang/openhuman/compare/client-v0.1.0...client-v0.1.1
[0.1.0]: https://github.com/Juwan-Hwang/openhuman/releases/tag/client-v0.1.0

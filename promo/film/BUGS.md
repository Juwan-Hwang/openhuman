# Bugs found while filming the OpenHuman launch film

Every bug below was hit while using OpenHuman for real to capture the film (2026-12-09 to 2026-12-11, sandbox: Debian aarch64, Xvfb,
Flutter 3.50.2 stable, Rust 1.93.0, Claude Code 2.1.306 and 2.1.337, Codex CLI 0.175.0, Chromium via Playwright).
Base commit: `beec04c` (main). Fixes live on branch `promo/launch-film` only, one commit per bug (nine), and as standalone
patches in `promo/film/patches/` (`git am promo/film/patches/000N-*.patch` on top of `beec04c`).

| ID | Title | Severity | Status |
|---|---|---|---|
| BUG-01 | Linux client opens a blank window: tray `setToolTip` throws `MissingPluginException` | Critical (Linux unusable) | Fixed `28e8908` |
| BUG-02 | Web client never loads: Dart SDK uses `dart:io` `HttpClient` | Critical (web unusable) | Fixed `f8ee6ef` |
| BUG-03 | Caller tools' title/auxiliary requests reach the human as phantom conversations | High | Fixed `394548e` |
| BUG-04 | Responses→Chat adapter drops `text.format` (structured output) | Medium | Fixed `793304a` |
| BUG-05 | Unread badge stays on a conversation that is open and already answered | Low | Fixed `06cf8ca` |
| BUG-06 | Messages→Chat adapter drops `output_config.format` (Claude Code's title comes back as plain text) | Medium | Fixed `f0d018e` |
| BUG-07 | Claude Code warns `Model "openhuman-human" isn't recognized` on every start; the seat's 复制环境变量 did not set Claude Code up | Low | Fixed `99d4961` |
| BUG-08 | Alice's own sent reply is invisible for its first frames (fades in from opacity 0 after the composer has already cleared) | Low | Fixed `d0b711f` |
| BUG-09 | Details pane: switching caller keeps the previous caller's tool cards (open form, typed input, result) under the new caller's tools; 执行 sends that input to the wrong tool | High | Fixed `b2ca61d` |


## 中文概要

拍摄这部宣传片时，我们真实地用了 OpenHuman（Linux 桌面端、网页端、Claude Code、Codex、curl），一共发现 9 个产品 bug，全部已在 `promo/launch-film` 分支修复，每个 bug 单独一个提交，并附带测试和独立补丁（`patches/000N-*.patch`，可在 `beec04c` 上 `git am`）。

| 编号 | 问题 | 严重程度 | 状态 / 提交 |
|---|---|---|---|
| BUG-01 | Linux 客户端打开后是空白窗口：托盘 `setToolTip` 在 Linux 上抛出 `MissingPluginException`，`runApp()` 之前就中断了 | 严重（Linux 不可用） | 已修复 `28e8908` |
| BUG-02 | 网页端一直停在加载中：Dart SDK 直接用了 `dart:io` 的 `HttpClient`，浏览器里不可用 | 严重（网页端不可用） | 已修复 `f8ee6ef` |
| BUG-03 | Claude Code / Codex 自动发出的“会话标题”等辅助请求，被当成真人消息投递给 Alice，变成一个多余的会话，而且客户端先打开它，导致她回复错了对象 | 高 | 已修复 `394548e` |
| BUG-04 | Responses→Chat 适配器丢掉 `text.format`（结构化输出约定），Codex 的标题请求无法被识别 | 中 | 已修复 `793304a` |
| BUG-05 | 已打开、已回复的会话上仍然挂着未读角标 “1” | 低 | 已修复 `06cf8ca` |
| BUG-06 | Messages→Chat 适配器丢掉 `output_config.format`，Claude Code 的标题请求拿回的是纯文本而不是 JSON | 中 | 已修复 `f0d018e` |
| BUG-07 | Claude Code 每次启动都提示 `Model "openhuman-human" isn't recognized`；客户端「复制环境变量」给出的变量不足以把 Claude Code 配好 | 低 | 已修复 `99d4961` |
| BUG-08 | Alice 发出的回复在最初几帧里看不见：输入框已经清空，自己的气泡却从透明度 0 开始淡入（420 ms），慢机器上像是消息没发出去 | 低 | 已修复 `d0b711f` |
| BUG-09 | 详情面板里“对方的工具”：从一个调用者切换到另一个调用者时，工具卡片沿用上一个人的状态（展开的表单、填好的命令、执行结果），出现在新调用者的另一个工具下面；此时点「执行」会把上一个人的参数发给另一个人的另一个工具 | 高 | 已修复 `b2ca61d` |

非产品问题（环境 / 第三方，仅记录，不改代码）：
- Codex 底部的「⚠ 2 warnings」：一个是沙箱缺少 bubblewrap（已安装，警告消失）；另一个是 Codex 不认识 `openhuman-human` 的模型元数据。Codex 只能通过 `model_catalog_json` 加载自定义模型目录，但每个条目都必须带 `base_instructions`，等于替换 Codex 自己的系统提示，会改变调用方工具真实发出的请求，所以不采用；录制画面里仍有「⚠ 1 warning」，成片里按“画外杂讯用「…」截掉”的规则把这一段替换成「…」（`comp.html` 的 `cutWarn`），没有改动任何真实输出的其他部分。
- 网页端的 CanvasKit 默认从 gstatic 加载，离线或有防火墙时页面空白；建议自托管时用 `--no-web-resources-cdn` 构建，或在文档中说明。
- Codex 0.175 会留下 `app-server` 守护进程，换了 key 或 base URL 也不生效，需要先结束它；值得在 Codex 接入文档里写一句。
- Codex 首次在目录里运行会询问是否信任该目录；输入太快会被当成粘贴（每秒不超过 13–15 个字符，回车前等 1.2 秒）。

---

## BUG-01 · Linux client opens a blank window (tray tooltip)
- **Severity:** Critical on Linux: the desktop client is unusable.
- **Component:** Flutter client, system tray. `client/lib/core/tray_service.dart`, `client/lib/main.dart`.
- **Repro:** `beec04c`, Flutter 3.50.2, tray_manager (client/pubspec.lock), Linux/X11 (Xvfb, no window manager). `cd client && flutter build linux --release && build/linux/*/release/bundle/openhuman`.
- **Expected:** the sign-in screen / conversation list.
- **Actual:** an empty window; the log shows a `MissingPluginException` for `setToolTip` on the `tray_manager` channel.
- **Root cause:** tray_manager implements `setToolTip` on Windows and macOS only. `TrayService.init()` awaited it without a guard inside `main()`, so the exception aborted `main()` before `runApp()`. `setWaiting()` calls it again on every waiting-count change.
- **Fix (commit `28e8908`, patch `patches/0001-*.patch`):** `_setToolTip()` skips platforms without a hover text (`trayToolTipSupported(defaultTargetPlatform)`: Windows, macOS) and catches `MissingPluginException`; `main.dart` logs tray-init failures instead of dying. Test: `client/test/tray_tooltip_test.dart`. Verified: Linux client launches and runs the whole film capture.

## BUG-02 · Web client never gets past loading (dart:io in the SDK)
- **Severity:** Critical on web: the Flutter web build cannot talk to the server.
- **Component:** Dart SDK used by the client. `sdks/dart/lib/src/client.dart`, `sdks/dart/pubspec.yaml`.
- **Repro:** `beec04c`, `cd client && flutter build web --release`, serve `build/web` same-origin with the server, sign in.
- **Expected:** conversation list and history load (REST) and replies stream (SSE).
- **Actual:** the app stays on its loading screen; the first REST call fails with an `Unsupported operation` error, because `dart:io` networking is not available on the web.
- **Root cause:** every REST call in `OpenHumanClient` used `dart:io` `HttpClient` directly.
- **Fix (commit `f8ee6ef`, patch `patches/0002-*.patch`):** a transport chosen by conditional import: `http_transport.dart` → `http_transport_io.dart` (HttpClient, unchanged on VM/desktop) / `http_transport_web.dart` (`fetch` through `package:web`, streamed body kept so SSE still streams) / `http_transport_stub.dart`. `OpenHumanHttpException` exported. Test: `sdks/dart/test/http_transport_test.dart` (131 SDK tests pass; run with `NO_PROXY=127.0.0.1`). Verified: the web build lists Alice's conversations and opens history (the film's web shots).

## BUG-03 · Title/auxiliary side calls reach the human as a phantom conversation
- **Severity:** High: the human answers the wrong conversation; the real question waits.
- **Component:** server, OpenAI/Anthropic-compatible ingress. `server/src/api/openai.rs`, `server/src/api/room_ingress.rs`, new `server/src/api/auxiliary.rs`.
- **Repro:** `beec04c` server; Claude Code 2.1.306 or 2.1.337 with `ANTHROPIC_BASE_URL` pointing at OpenHuman; type one message. Also Codex CLI 0.175.0 (`/v1/responses`).
- **Expected:** Alice sees exactly one message from Leo.
- **Actual:** Claude Code's session-title request ("Generate a concise title…" with the user's text) is delivered too, as a second "Leo" conversation, and the client opens it first; Alice's reply goes to the title call. Codex's thread-title call does the same.
- **Root cause:** auxiliary requests (title, suggestions, structured side calls) were routed like real messages whenever a person's device was attached.
- **Fix (commit `394548e`, patch `patches/0003-*.patch`):** `auxiliary.rs` answers them locally and deterministically, with no model: a title is the first words the person typed (CJK-aware, capped to the schema's `maxLength`, Codex's "User prompt:" wrapper stripped), suggestion lists are empty, a JSON schema gets the simplest valid value; streaming and non-streaming. Only an agent seat that is the sole responder still receives them (`aux_goes_to_seat`). Tests: unit tests in `auxiliary.rs`, `server/tests/auxiliary_local.rs` (asserts no `message.received` for CC and Codex title calls). Verified with CC 2.1.306 and 2.1.337 and Codex 0.175: one message reaches Alice, the title is answered locally, her reply streams back.

## BUG-04 · Responses→Chat adapter drops `text.format`
- **Severity:** Medium: structured-output contracts from Responses API callers are lost.
- **Component:** server adapters. `server/src/api/adapters.rs` (`responses_to_chat`).
- **Repro:** Codex CLI 0.175.0 → `POST /v1/responses` with `text.format = {type: json_schema, name: codex_output_schema, schema: {title…}}`.
- **Expected:** the Chat request carries `response_format` with the same schema (and the call is recognised as auxiliary).
- **Actual:** `response_format` missing; the title call looked like a normal message (feeding BUG-03) and any answer could not honour the schema.
- **Root cause:** `responses_to_chat()` copied model, input, tools, max tokens, user and metadata, but not `text.format`.
- **Fix (commit `793304a`, patch `patches/0004-*.patch`):** map `text.format` `json_schema` / `json_object` onto Chat `response_format`. Test: `responses_text_format_becomes_response_format`. Verified: Codex's title answered `{"title":"Alice, is the staging deploy"}`.

## BUG-05 · Unread badge stays on an open, answered conversation
- **Severity:** Low (cosmetic, but it tells Alice someone is still waiting).
- **Component:** Flutter client state. `client/lib/core/sdk_provider.dart` (`ConversationListNotifier`: `message.received` handler, `markRead`, `markAnswered`), `client/lib/features/chat/chat_controller.dart` (~374 first history load, ~582 first message with nothing open).
- **Repro:** fixed build on this branch, Linux client. Fresh sign-in with no conversation open; Leo writes from Claude Code; the client opens Leo's conversation by itself; Alice answers. Seen in both film captures (`session/en|zh/client.mkv`, end of take): Leo's row shows Alice's own answer as its preview (EN take: 「你：Sure. Send me the link, I'm…」, ZH take: 「你：可以，把链接发我，四点半…」) and still carries an unread badge **1**. Sam's row, which Alice opened by clicking, has no badge.
- **Expected:** no unread badge on a conversation that is open and answered.
- **Actual:** badge "1" remains until the row is clicked again.
- **Root cause:** `message.received` increments `unread` when `active == null` (sdk_provider.dart ~547); the chat controller then opens the conversation by writing `activeConversationIdProvider` directly (chat_controller.dart ~374, ~582) instead of `selectConversation()`, so `markRead()` never ran; `markAnswered()` did not clear `unread` either.
- **Fix (commit `06cf8ca`, patch `patches/0005-*.patch`):** the conversation list listens to `activeConversationIdProvider` and marks whatever becomes active as read, so every path that opens a conversation (click, first history load, first message with nothing open) clears its badge; `markAnswered()` sets `unread = 0` (replying means reading). Test: `client/test/unread_open_test.dart` (first message auto-opened → 0; set active → 0; reply → 0; answer arriving in the open conversation → 0); all four fail on the unfixed code (`Expected: <0> Actual: <1>`) and pass with the fix. Full client suite passes (`flutter test`: 199 passed).
- **Re-filmed:** both cuts were recaptured on the build with all eight fixes; Leo's row has no badge after Alice answers.

## BUG-06 · Messages→Chat adapter drops `output_config.format`
- **Severity:** Medium: Anthropic Messages callers lose their structured-output contract.
- **Component:** server adapters. `server/src/api/adapters.rs` (`messages_inner`, new `messages_response_format`).
- **Repro:** Claude Code 2.1.337 → `POST /v1/messages` session-title call with `output_config: {format: {type: json_schema, schema: {title…}}}`; or `cargo +1.93.0 test --release --test auxiliary_local` on `793304a`.
- **Expected:** the title comes back as JSON matching the schema, `{"title": "Alice, got 10 minutes to"}`.
- **Actual:** plain text `Alice, got 10 minutes to`; `tests/auxiliary_local.rs:89` failed with `title is JSON: expected value`. Claude Code tolerated it (the title call was still answered locally, BUG-03), but the contract was broken.
- **Root cause:** `anyllm_translate`'s typed `MessageCreateRequest` has no field for `output_config` (nor the older top-level `output_format`), so the parse dropped it before `translate_request()`, and the Chat request never got `response_format`. Same class of bug as BUG-04 on the Responses side.
- **Fix (commit `f0d018e`, patch `patches/0006-*.patch`):** read `output_config.format` (or `output_format`) from the raw body before the typed parse and set Chat `response_format` (`json_schema` with name/schema/strict, or `json_object`). Test: `messages_output_config_format_becomes_response_format`; `tests/auxiliary_local.rs` passes again. Full server suite passes (`cargo +1.93.0 test --release -j 2`: 299 passed, 8 ignored).

## BUG-07 · Claude Code warns "Model isn't recognized" on every start
- **Severity:** Low: a yellow warning in Leo's terminal at every start, and Claude Code guesses the context window.
- **Component:** Flutter client, the seat's share sheet (复制环境变量). `client/lib/features/chat/share_sheet.dart` (`shellEnvFor()`).
- **Repro:** `f0d018e`; Claude Code 2.1.337 with `ANTHROPIC_BASE_URL` at OpenHuman and `--model openhuman-human`, set up with the variables the client's share sheet copies.
- **Expected:** a clean start, as with any recognised model.
- **Actual:** `⚠ Model "openhuman-human" isn't recognized · context assumed to be 1m tokens · update Claude Code, or see the docs` under the banner (visible in the earlier film captures).
- **Root cause:** Claude Code learns context windows only for its own model ids: its gateway discovery reads `/v1/models?limit=1000` but keeps only ids matching `/(claude|anthropic)/i`, and "recognized" means present in Anthropic's own catalog. No `/v1/models` metadata from the server can remove the warning. Claude Code's own remedy is `CLAUDE_CODE_MAX_CONTEXT_TOKENS`, which the share sheet did not export (it did not give the `ANTHROPIC_*` set either).
- **Fix (commit `99d4961`, patch `patches/0007-*.patch`):** `shellEnvFor()` (pure) now exports `ANTHROPIC_BASE_URL`, `ANTHROPIC_API_KEY`, `ANTHROPIC_MODEL` and `CLAUDE_CODE_MAX_CONTEXT_TOKENS=1000000` (the server's default window, `OPENHUMAN_MODEL_CONTEXT_WINDOW`) next to the OpenAI variables. Test: `client/test/claude_code_env_test.dart`; `flutter test`: 202 passed. Verified: the film's Claude Code (`session/cc/run_cc.sh` exports the same variable) starts with no warning in both new captures.

## BUG-08 · Alice's own sent reply is invisible for its first frames
- **Severity:** Low (on a fast machine it is a 420 ms fade; on a slow one the reply looks lost for over half a second).
- **Component:** Flutter client, message stream. `client/lib/features/chat/stream/message_stream.dart` (`Enter` animation).
- **Repro:** `f0d018e`, Linux client on Xvfb (software GL): Alice types an answer and presses Ctrl+Enter. Seen in the earlier ZH capture at about 30 s of the film.
- **Expected:** her words leave the composer and appear as her bubble in the same frame.
- **Actual:** the composer clears and the list preview already shows 「你：…」, but the conversation shows no bubble: the newest row is wrapped in the `Enter` fade, which starts at opacity 0, also for her own message. On Xvfb the first repaint after Ctrl+Enter came ~1.1 s later and the app then stalled ~0.6 s on that frame, so the film cut away before the bubble was visible.
- **Root cause:** the `Enter` animation was applied to every newest row, including rows the user just sent.
- **Fix (commit `d0b711f`, patch `patches/0008-*.patch`):** rows that are my own no longer fade in; messages from the other side still enter as before. Test: `client/test/chat_screen_test.dart` 'a sent reply is drawn in the next frame and stays (Ctrl+Enter)' (failed before: opacity 0.0); `flutter test`: 202 passed. Verified in the new captures: the bubble is drawn in the same frame the composer clears (`film/data/<lang>/footage/client/count.json`: `send_frame == sent_frame`).

---

## BUG-09 · Switching caller keeps the previous caller's tool cards (wrong input to the wrong tool)
- **Severity:** High. Running a caller's tool from the client is a real action on that person's machine (Claude Code / Codex execute it). After a switch, the card under one tool's name carried another tool's form and input, so 执行 could send the wrong command to the wrong person's tool.
- **Component:** Flutter client, details pane (the caller's tools). `client/lib/features/chat/agent_runtime_panel.dart` (`RuntimeTools`, `_ToolCard`).
- **Repro:** `99d4961`, Linux client. Leo (Claude Code 2.1.337) and Mia (Codex 0.175.0) each write to Alice. In Leo's conversation Alice opens the details pane (Ctrl+I) → 高级 → `Bash`, types `npm test`, presses 执行 (works: Claude Code asks Leo, runs it, the result shows). She then opens Mia's conversation. Screenshots: `session/verify/bug09/`.
- **Expected:** Mia's tools, each with its own empty form.
- **Actual:** Mia's third tool, `list_mcp_resources`, shows Leo's open `Bash` form (命令 `command` = `npm test`) and its ✔ result; Mia's first tool, `exec_command`, opens Claude Code's `Agent` form (`description`, `prompt`) and its summary reads "2 项必填" instead of 1. Pressing 执行 there sends `Agent`'s/`Bash`'s fields to Mia's tool.
- **Root cause:** the cards were built in a `for` loop without keys, so Flutter matched each `_ToolCard` State to the new list by position. The State holds `late final _form = ToolFormController(schema of the capability it was first built with)`, `_expanded` and `_invocationId`, so all three survived the switch. The pane also read the active conversation with `ref.read` (not watched).
- **Fix (commit `b2ca61d`, patch `patches/0009-*.patch`):** each card is keyed by (agent, conversation, tool), so a different caller or tool gets a fresh card; the active conversation is watched. Test: `client/test/runtime_tools_switch_test.dart` (fails before the fix: "npm test" still shown under Mia's tools; passes after; `flutter test`: 203 passed). Verified in the v3 captures: Mia's `exec_command` opens its own `cmd` form and runs `git log --oneline -3` in Mia's repo.

---

## Not product bugs (environment / third-party notes)
- **CanvasKit from gstatic.** `flutter build web` points CanvasKit at `www.gstatic.com/flutter-canvaskit/…`. Offline or firewalled, the web client shows nothing. The capture routes those URLs to `build/web/canvaskit/`. Suggestion for self-hosters: build with `--no-web-resources-cdn` (or document it).
- **Codex app-server daemon keeps its old key and auto-updates.** Codex 0.175 leaves an `app-server` daemon (and a `daemon-updater`) running in `CODEX_HOME`; a new `OPENAI_API_KEY` / base URL is ignored until it is killed. `session/codex/run_codex.sh` kills it before each take. Worth a line in OpenHuman's Codex setup docs.
- **Codex trust-folder prompt.** First run in a folder asks to trust it; answered once and saved in `session/codex/home/config.toml`. Also: Codex treats fast typing as a paste burst; type ≤ 13–15 chars/s and wait 1.2 s before Enter.
- **Codex footer "⚠ 2 warnings".** (1) "Codex could not find bubblewrap on PATH": the sandbox image lacked the `bubblewrap` package; installed (`/workspace/tools/provision.sh`), the warning is gone. (2) "Model metadata for `openhuman-human` not found. Defaulting to fallback metadata": Codex only knows its own model catalog. Its config can load a custom catalog (`model_catalog_json` / a provider `model_catalog_url`), but every entry must carry `base_instructions` (or an instructions template), which would replace Codex's own system prompt in the request it sends. That changes what the caller's tool says, so it is not used; the captured footer still shows "⚠ 1 warning". The film cuts that footer segment with "…" (off-message rig noise, the launch-film rule; `cutWarn` in `comp.html`), nothing else in the pane is touched. Worth a line in OpenHuman's Codex setup docs.
- **Capture rig: dropped keystrokes.** In the first v3 EN take, `xdotool type` lost the last three keys of Alice's answer to Mia (the script typed "…Approved."; the composer already showed "…Approv" before she sent it, and that is what reached the server and Codex, so nothing in OpenHuman truncated it). `session/verify_capture.py` now fails a take unless every answer Alice typed reached its caller whole (`replies_whole`), and EN was recaptured (2026-12-12).
- **Claude Code shows tool calls collapsed by default.** Without `--verbose`, Claude Code 2.1.337 folds a finished read-only command into "Ran 1 shell command"; the film's Claude Code runs with `--verbose` so the real `Bash(npm test)` call and its output stay readable. Codex likewise folds `cat` into "Explored · Read"; the film's Codex config sets `[tui] collapse_turn_details = false`, and Alice runs `git log` there.

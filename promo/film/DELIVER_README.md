# OpenHuman — launch film

Everything used to make the OpenHuman launch film: two monolingual cuts (EN / ZH), 46 s (23 bars at 120 BPM), 1920×1080,
30 fps, H.264 High CRF 16 + AAC 256 kb/s 48 kHz, two-pass loudnorm to −14 LUFS (true peak ≤ −1.5 dBTP). This is **v3**.

- Finished cuts: `deliver/openhuman-launch-en.mp4`, `deliver/openhuman-launch-zh.mp4`
- Review stills: `review/` (14 v3 key moments, EN and ZH)
- Bugs found while filming, with fixes: `BUGS.md` and `patches/` (one commit per fix on this branch)
- Rebuild: `sh reproduce.sh` (Python 3.12 + ffmpeg 7; installs Playwright/Chromium, three.js r170 and earshot @925ebe5)

**Thesis:** 在你已经打开的工具里，直达一个真人 / *In the tool you already have open, reach a real person.*
**Tagline:** Human-as-an-API. No AI in the middle: a person asks from Claude Code, Codex or curl, and a person answers, and can
run the caller's own tools on the caller's machine when the caller says yes.

## Storyboard (120 BPM, bar = 2 s; every section starts on a bar line, where the hits are)

| time (s) | section | what is on screen | carry into the next cut |
|---|---|---|---|
| 0–6 | 3D open | the Apricot head-dot blinks three times in the dark, the `>` swings in beside it, the camera pushes into the dot | the full-frame Apricot field |
| 6–10 | thesis | the thesis arrives word by word as real-shaped SSE `data:` chunks (each chunk prints in its own band above the headline) | the field closes to the typing caret; the caret drops to Claude Code's prompt and the window opens around it |
| 10–13 | Claude Code | Leo types his question into Claude Code 2.1.337 (real tmux snapshots) | the dot is Claude Code's cursor |
| 13–17 | dive + peel | pull back through the **real request body Claude Code sent for that one sentence** (system prompt, 13 tool schemas, reminders: 55,466 B EN / 55,477 B ZH), framed above the caption band; the counter runs up, then the wrapper falls away and the counter drops to the sentence's own bytes (57 B / 68 B) | the dot lifts off the end of Leo's sentence |
| 17–20 | Alice opens his tools | the sentence lands in Alice's real OpenHuman Linux client (x11grab footage); she opens the details pane on **Leo's own tools**, opens `Bash`, types `npm test` and presses 执行 | the dot rides her text in the command field, presses 执行, and carries the call to Leo's terminal |
| 20–24 | the tool runs on Leo's machine | Leo's Claude Code shows its own permission prompt (`Bash command · npm test · Do you want to proceed?`), Leo says yes, and the real output (`✔` ×4, `pass 4`) prints in his terminal | the dot rides the end of the command's output back to her |
| 24–28 | result, her answer | the result card in her pane (`结果 · 已完成`); she types her answer ("Ran your tests: all 4 pass. Ship it." / 「跑了你的测试，4 个全过，可以上线」) and sends it; her bubble stays up before the cut | her sent bubble |
| 28–30 | back in his terminal | her answer lands under the output of the command she ran, in the window he asked from | the dot blinks at the end of her answer |
| 30–35 | any tool | Mia asks from Codex 0.175; the `git log --oneline -3` Alice ran in Mia's repo and Alice's answer ("Saw it: Staging: web 4f2a1c. Approved."); Sam's real curl call | the dot rides Mia's input, her question, Alice's answer, then curl's cursor |
| 35–38 | grid | pull back to a 2×2 of Claude Code, Codex, curl and Alice's web client | the dot leaves the grid |
| 38–40 | line | "No AI in the middle." / 「中间没有 AI」 | the caret swells to fill the frame |
| 40–46 | end | 3D reprise: out of the head, the shoulders rise (the dot was a person), the mark lands pixel-matched on the vector lockup; the wordmark opens, Human-as-an-API, and curl's real last line `data: [DONE]` | — |

## The tool-call beat (new in v3)

This is OpenHuman's real tool path, filmed end to end on the fixed build, nothing staged:
Alice's details pane (Ctrl+I → 高级 → the caller's tool card → form → 执行) sends a WebSocket `tool.invoke`; the server streams
it to the caller as a `tool_use` (Messages, Claude Code) or a `function_call` (Responses, Codex); **the caller's own tool runs
on the caller's machine** (Claude Code asks Leo first; Leo approves); the output comes back as `tool_result` → WebSocket
`tool.result` → the card's 结果. Then Alice writes her answer herself; Ctrl+Enter sends it and ends the turn. Claude Code runs
with `--verbose` so the `Bash(npm test)` call stays expanded; Codex runs with `[tui] collapse_turn_details = false`. Leo and Mia
each have a small real repo (`session/cc/make_repo.sh`: `npm test` → 4 passing; `session/codex/make_repo.sh`: a web repo with
the staging commit). While building this beat we found BUG-09 (below).

## Copy (EN | ZH)

| beat | EN | 中文 |
|---|---|---|
| thesis | In the tool you already have open, / reach a real person. | 在你已经打开的工具里， / 直达一个真人 |
| Claude Code | Leo writes from Claude Code. · No new app. The tool he already has open. | Leo 在 Claude Code 里写下一句话 · 不用换应用，就在他已经打开的工具里 |
| dive | His tool sends all of this. · System prompt, tool schemas, reminders: the real request. | 他的工具发出的是这些 · 系统提示、工具定义、提醒，这是真实的请求 |
| peel | Alice reads only his words. · OpenHuman peels the wrapper off. | Alice 只读到他写的那句话 · OpenHuman 把外面这层剥掉 |
| his tools | Alice opens Leo's tools. · His own tools, listed in her OpenHuman desktop client. | Alice 打开 Leo 的工具 · 他自己的工具，列在她的 OpenHuman 桌面客户端里 |
| tool call | Alice runs Bash in Leo's terminal. · He approves. The real command runs on his machine. | Alice 直接调用 Leo 终端里的工具 · 他点头同意，命令就在他自己的机器上真实运行 |
| result | A real person answers. · She reads the output, then writes back herself. | 回答的是一个真人 · 她看过结果，再亲手写回去 |
| reply | Her answer lands in his terminal. · The same window he asked from. | 她的回答回到他的终端里 · 还是他提问的那个窗口 |
| tools | Any tool that speaks the API. · Claude Code, Codex, plain curl. | 任何会说这套 API 的工具 · Claude Code、Codex，或者一行 curl |
| web | Each caller, its own conversation. · Here in her web client. | 每个来找她的人，各自一段对话 · 这是她的网页端 |
| line | No AI in the middle. · A person asks. A person answers. | 中间没有 AI · 一个人问，一个人答 |
| end | Human-as-an-API · github.com/Juwan-Hwang/openhuman | Human-as-an-API · github.com/Juwan-Hwang/openhuman |

Terminal text, request bytes and the clients' own UI are data and are never translated.

## What is real

- Build: all footage comes from the build with all nine fixes (BUG-01…09, HEAD `b2ca61d`): this branch's `openhuman-server` (release, Rust 1.93.0; no server change since BUG-07/08), the Linux client and the web client, rebuilt from `b2ca61d` before the v3 captures.
- Callers: Claude Code 2.1.337 (Leo, `--verbose`, started with the variables the fixed share sheet exports, including `CLAUDE_CODE_MAX_CONTEXT_TOKENS`), Codex CLI 0.175.0 (Mia), curl (Sam), each with its own caller key, pointed at the local server. Nobody else in the loop: Alice's answers were typed into the real client, and the commands she ran (`npm test` in Leo's repo, `git log --oneline -3` in Mia's) really ran there.
- Alice: the OpenHuman Flutter Linux desktop client (Flutter 3.50.2, Xvfb, no window manager, recorded with ffmpeg x11grab) and the Flutter web build (Playwright), both built from this branch.
- Captures: `session/en/` (2026-12-12) and `session/zh/` (2026-12-11), one full take per language by `session/go.sh <lang>` → `session/capture_main.py` (+ `capture_web.py`), each checked by `session/verify_capture.py` (3 messages received, the 2 title calls answered locally as JSON, recording length, curl ends `data: [DONE]`, and every answer Alice typed reached its caller whole). `scripts/prep_data.py <lang>` turns a take into `film/data/<lang>/`; nothing is retyped.
- The dive is the byte-exact body of the request Claude Code sent for Leo's sentence: the largest `POST /v1/messages` in `session/<lang>/tee/` that opens the turn (no assistant message yet) — 55,466 B EN / 55,477 B ZH. (`prep_data.py` now splits each tee file into its requests by `Content-Length`: Claude Code keeps its connection alive, and one file can hold the title call and a later request.)
- The only edit to captured output: Codex's footer counter "⚠ 1 warning · f2 to view" (Codex's own model-metadata notice, see below) is cut with "…", the launch-film rule for off-message rig noise. Everything else in every pane is as captured.
- Keys in captures are masked (`scripts/scan_secrets.py --fix`, which now keeps CRLF line ends); the curl command on screen shows `ohk_••••••••`.

## Bugs found & fixed while filming

Filming meant using OpenHuman for real on Linux, on the web, from Claude Code and from Codex, and that turned up nine bugs. All nine are fixed on this branch, one commit each, with tests; each is also a standalone patch in `patches/` (`git am` on top of `beec04c`). Full write-ups (repro, versions, expected/actual, root cause), plus a Chinese summary, are in `BUGS.md`.

| ID | bug | fix | commit |
|---|---|---|---|
| BUG-01 | Linux client opened a blank window: tray `setToolTip` threw `MissingPluginException` before `runApp` | platform guard + catch (`client/lib/core/tray_service.dart`, `main.dart`), test | `28e8908` |
| BUG-02 | Web client never loaded: the Dart SDK used `dart:io` `HttpClient` | conditional-import transport, `fetch` on web with SSE streaming kept (`sdks/dart/lib/src/http_transport*.dart`), test | `f8ee6ef` |
| BUG-03 | Claude Code / Codex title calls reached Alice as phantom conversations (opened first, so her reply went to the wrong one) | auxiliary calls answered locally and deterministically, no model (`server/src/api/auxiliary.rs`), unit + integration tests | `394548e` |
| BUG-04 | Responses→Chat adapter dropped `text.format` | mapped to `response_format` (`server/src/api/adapters.rs`), test | `793304a` |
| BUG-05 | unread badge stayed on an open, answered conversation | whatever becomes the active conversation is marked read; replying clears the count (`client/lib/core/sdk_provider.dart`), test `client/test/unread_open_test.dart` | `06cf8ca` |
| BUG-06 | Messages→Chat adapter dropped `output_config.format`, so Claude Code's title came back as plain text instead of JSON | read from the raw body and mapped to `response_format` (`server/src/api/adapters.rs`), test | `f0d018e` |
| BUG-07 | Claude Code warned `Model "openhuman-human" isn't recognized` on every start; the seat's copied env did not set Claude Code up | share sheet exports `ANTHROPIC_*` and `CLAUDE_CODE_MAX_CONTEXT_TOKENS` (`client/lib/features/chat/share_sheet.dart`), test `client/test/claude_code_env_test.dart` | `99d4961` |
| BUG-08 | Alice's own sent reply was invisible for its first frames (faded in from opacity 0 after the composer had cleared) | own rows are drawn at once, no fade-in (`client/lib/features/chat/stream/message_stream.dart`), test in `client/test/chat_screen_test.dart` | `d0b711f` |
| BUG-09 (High) | details pane: switching caller kept the previous caller's tool cards (open form, typed command, result) under the new caller's tools, so 执行 could send one person's command to another person's tool | each card keyed by (agent, conversation, tool); the active conversation is watched (`client/lib/features/chat/agent_runtime_panel.dart`), test `client/test/runtime_tools_switch_test.dart` | `b2ca61d` |

Both cuts were captured on the build with all nine fixes: Leo's row carries no unread badge after Alice answers (BUG-05), Claude Code starts with no warning (BUG-07), Alice's sent bubble is drawn in the frame her composer clears (BUG-08), and Mia's `exec_command` opens its own form after Alice ran Leo's `Bash` (BUG-09).

Still on screen, not an OpenHuman bug: **Codex's "⚠ 1 warning"** ("Model metadata for `openhuman-human` not found. Defaulting to fallback metadata"). Codex only knows its own model catalog; its config can load a custom one (`model_catalog_json`), but every entry must carry `base_instructions`, which would replace Codex's own system prompt in the request it sends, so it is not used. The film cuts the footer counter with "…" (see "What is real"); a line in OpenHuman's Codex setup docs would help users. The other Codex warning (bubblewrap missing) was the sandbox image and is gone.

Also noted (not OpenHuman bugs): CanvasKit loads from gstatic, Codex's app-server daemon keeps an old key and auto-updates, Codex's trust-folder prompt, and the capture rig once dropped Alice's last keystrokes (now caught by `verify_capture.py`). See `BUGS.md`.

## QA (launch-film skill step 10; outputs in `qa/`)

All checks below ran on the final v3 cuts (46 s, footage from the build with all nine fixes, HEAD `b2ca61d`); none of them found a defect in the picture or the sound, so the MP4s were not re-rendered after QA.

| check | result |
|---|---|
| spec | both cuts 46.000 s (23 bars at 120 BPM), 1920×1080, 30 fps, H.264 High + AAC LC 256 kb/s 48 kHz |
| audio (`qa/qa_audio_*.txt`) | −14.0 LUFS integrated; true peak −1.7 dBTP EN / −1.6 dBTP ZH; all 13 hits (2, 6, 10, 13, 15, 17, 20, 24, 28, 30, 35, 38, 40 s) within 20 ms of an onset |
| static holds (`scripts/qa_static.py` on the MP4s, `qa/qa_static_*.txt`) | no stretch over 0.9 s where fewer than 60 px change frame to frame, either cut. (`qa/qa_static_before.txt` is the v2 record: three holds that `drift()` fixed then.) |
| overlap (`scripts/qa_overlap.py`, `qa/qa_overlap.txt`) | 0 of 1,380 frames per cut (0–46 s) where an SSE chunk line overlaps a headline or caption word |
| copy lint (`qa/lint_copy.txt`) | clean. Banned: the sister product's pitch ("Anything to API", "万物皆可 2API", "anything that can sit at a terminal") and chatbot / digital-human / avatar / AI-assistant terms, EN and ZH |
| handoff (`qa/handoff.txt`) | 0 px between the last 3D end frame and the vector lockup, for the apricot head and for the `>` (end shot re-rendered for `T.end` = 40; frames byte-identical to v2) |
| accent (`scripts/qa_accent.py --accent FF8A5C --allow 0-6.6 39.4-46`, `qa/qa_accent_*.txt`) | outside the 3D bookends, frames flagged only inside the captured footage, 16.9–27.9 s (EN 23 of 460 checked frames, ZH 35): the OpenHuman client's own apricot UI (the "waiting" pill beside Leo's name, the 发送 send button) and Claude Code's orange "Burrowing…" spinner, each next to the carry dot. That is real product UI, so it stays as captured; everywhere else the apricot belongs only to the carry |
| secrets (`scripts/scan_secrets.py`, `qa/scan_secrets.txt`) | 0 findings in every text file this branch commits under `promo/film` (`git ls-files -co --exclude-standard`, images/audio/video excluded). Found and fixed in this pass: the EN take's six raw request captures (`session/en/tee/*-req.bin`) had been masked by an older `--fix` that rewrote them in text mode and dropped their CRLF header line ends; they were copied again from the raw tee and masked with the current `--fix`, which keeps CRLF (all 24 tee files now end header lines in CRLF). The request bodies are byte-identical either way, so the dive (`film/data/en/wall.json`, 55,466 B) and the film did not change |
| contact sheets (`qa/sheet_en.png`, `qa/sheet_zh.png`, one tile per second from the final MP4s) | looked at every second of both cuts: no clipping, no caption over UI or bytes, no language leaking between cuts, no empty holds. Windows cut at the frame edge appear only mid-whip (12, 13, 18 s), and the carry dot passes over Alice's result text for two frames at 24.0 s on its way to the `结果 · 已完成` label |

## Changed in this version (v3)

| part | change |
|---|---|
| pacing | 52.5 s → 46 s (23 bars): thesis 6 → 4 s, Claude Code 5 → 3 s, dive 7 → 4 s; typing is a fixed-length line (her answer 1.6 s, Mia's line 1.0 s) instead of real speed; Claude Code's "Running…" wait after Leo's yes is cut; the score's sections follow the new bars |
| tool-call beat | new 17–28 s: Alice opens Leo's own tools, runs `Bash · npm test`, Leo approves in his Claude Code, the real output prints there and comes back to her as the result; in Codex, the `git log --oneline -3` she ran in Mia's repo |
| footage | EN and ZH recaptured on the nine-fix build (`b2ca61d`); EN taken again on 2026-12-12 because the rig dropped the last keys of Alice's answer to Mia ("…Approv") |
| request bytes | the dive now shows the request for Leo's sentence alone (55,466 B EN / 55,477 B ZH): the first v3 prep had counted a whole keep-alive connection (title call + headers + request, ~61 KB) |
| carry | the dot rides what is drawn in each frame: her command as the client draws it (`field_end`, measured on the footage), past the `结果 · 已完成` label (not over the green check), outside her sent bubble, Mia's input and then her question and Alice's answer in Codex; it lifts off Leo's sentence instead of running back over it |
| holds | her sent bubble stays up ~0.8 s before the whip back to Leo; Alice's answer in Codex is up ~1.2 s before the cut to curl |
| captions | the request wall is framed above the caption band and fades out at y 780–820, so no caption sits on its bytes; the Claude Code and peel captions end before the next window enters |
| 3D | end shot re-rendered for `T.end` = 40 with `--handoff comp.html` (byte-identical frames; handoff 0 px) |

## Layout

| path | what |
|---|---|
| `film/comp.html` | the whole film as one seekable timeline (`?lang=en|zh`, `?t=`, `?hud`) |
| `film/o3d.html`, `r3d_seq.py` | three.js head-dot / `>` / shoulders 3D shots from the real lockup outlines; `film/frames/{open,end}` are the committed renders (end shot pixel-matched via `comp.html`'s `__handoff()`) |
| `film/data/`, `session/` | real captures (see above) and the scripts that made them |
| `film/fonts/`, `film/brand/lockup.svg` | JetBrains Mono (PingFang SF is not committed: `setup.sh` downloads it), the outline lockup copied from `assets/brand/svg/openhuman-horizontal-duo-dark.svg` |
| `render_film.py` | frame renderer with linear-light motion blur |
| `music.py`, `sound.py`, `audio/` | original numpy score (120 BPM, A minor, fixed seeds) and earshot SFX placed from the comp's events; committed mixes and stems |
| `encode.sh` | two-pass loudnorm to −14 LUFS, H.264 CRF 16 / AAC 256k |
| `BUGS.md`, `patches/` | the bugs above (`patches/0001…0009`, `git am` on `beec04c`) |
| `scripts/qa_static.py`, `scripts/qa_overlap.py`, `session/verify_capture.py` | static-hold check, SSE-chunk/headline overlap check, per-take capture check (`session/verify/capture_<lang>.json`, incl. `replies_whole`) |
| `session/cc/make_repo.sh`, `session/codex/make_repo.sh` | Leo's and Mia's small real repos for the tool-call beat |

## Rebuild

```
sh setup.sh                                    # pip requirements, Playwright Chromium, three.js r170, earshot @925ebe5
python3 -m http.server 8777 --directory film &
sh reproduce.sh                                # 3D frames → film frames → music → SFX → encode, both languages
```
Re-capturing needs the server, the Linux client, Claude Code and Codex installed (see `session/go.sh`). Rendered frames (`film/out/`) are not committed. A different Chromium build may shift edge pixels slightly, never content or timing.

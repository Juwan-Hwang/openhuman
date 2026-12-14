<div align="center">

**简体中文** | [English](README.en.md)

<img src="assets/brand/png/openhuman-appicon.png" alt="OpenHuman" width="128" height="128">

# OpenHuman

**Human-as-an-API 运行时**：在你已经打开的工具里，直达一个真人。

<p>
  <a href="https://github.com/Juwan-Hwang/openhuman/releases"><img alt="Latest client release" src="https://img.shields.io/github/v/release/Juwan-Hwang/openhuman?filter=client-v*&display_name=tag&label=client&color=FF8A5C"></a>
  <a href="https://github.com/Juwan-Hwang/openhuman/actions/workflows/ci.yml"><img alt="CI" src="https://img.shields.io/github/actions/workflow/status/Juwan-Hwang/openhuman/ci.yml?branch=main&label=CI&logo=githubactions&logoColor=white"></a>
  <a href="https://github.com/Juwan-Hwang/openhuman/actions/workflows/client-release.yml"><img alt="Client release workflow" src="https://img.shields.io/github/actions/workflow/status/Juwan-Hwang/openhuman/client-release.yml?label=client%20release&logo=githubactions&logoColor=white"></a>
  <a href="LICENSE"><img alt="License: MIT" src="https://img.shields.io/github/license/Juwan-Hwang/openhuman?color=blue"></a>
</p>
<p>
  <a href="server/"><img alt="Server: Rust + Axum" src="https://img.shields.io/badge/server-Rust%20%2B%20Axum-CE422B?logo=rust&logoColor=white"></a>
  <a href="client/"><img alt="Client: Flutter" src="https://img.shields.io/badge/client-Flutter-02569B?logo=flutter&logoColor=white"></a>
  <a href="sdks/dart/"><img alt="SDK: Dart" src="https://img.shields.io/badge/SDK-Dart-0175C2?logo=dart&logoColor=white"></a>
  <img alt="Platforms" src="https://img.shields.io/badge/platforms-Windows%20%7C%20macOS%20%7C%20Linux%20%7C%20Android%20%7C%20iOS%20%7C%20Web-16171C">
</p>

[这是什么](#openhuman-是什么) · [功能](#功能) · [下载](#下载) · [快速开始](#快速开始) · [API](#api-一览) · [文档](docs/)

</div>

---

## 宣传片 / Launch film

https://github.com/user-attachments/assets/c0ca64d3-562b-4a2e-8199-685bf232436e

---

## OpenHuman 是什么

OpenHuman **不是**聊天机器人，不是数字人，不是用 AI 替代真人的平台，也不是本地编程助手的审批工具。**这个软件里没有 AI。**

OpenHuman 是一套开放协议和运行时，把**一个真人变成可编程的 API 端点（Human-as-an-API）**。这是一种联系人的新方式：直接从你已经打开的工具里找到对方。

### 核心理念：两个人，一场对话

每个人一整天都开着某个工具：IDE、命令行，或者 Trae、Cursor、WorkBuddy、Claude Code 这样的工作环境。OpenHuman 让这个工具同时成为**直达另一个人的专线**。工具只是通道。

你只需在自己的工具里配置一次 OpenHuman（`Base URL` + `API Key` + `model: openhuman-human`）。之后就只是两个人之间的对话：

1. **你来写。** 就在你平时工作的地方给 Alice 写消息：不用装新应用，也不用离开工作区去开邮件、Slack 或微信。
2. **你的话原样送达。** OpenHuman 会剥掉工具额外包上的那一层：系统提示词、工具定义、记忆提醒。Alice 读到的是*你*真正打的字，而不是一大堆 token。
3. **Alice 来回答。** 她的 OpenHuman 客户端（桌面或手机）通过 WebSocket 实时收到消息，不在线时收到推送通知，然后用她自己的话回复。
4. **她的回复流式回到**你的窗口里，边写边到。

中间没有 AI。你的工具负责传送；另一端是一个真人，替自己作答。

因为入口就是标准的 OpenAI Chat Completions，任何支持这种格式的工具都可以当通道。不管用的是哪个工具，送到 Alice 面前的是一个人的消息，传回来的是一个人的回答。

> **关于用词。** 服务端代码和文档里，*agent* 或 *caller* 指在自己工具里写消息的人，*human* 或 *seat* 指在 OpenHuman 客户端里回答的人。两边都是人。

```
You, typing in your own tool ──(OpenAI-compatible HTTP/SSE)──▶ OpenHuman Server
                                                                     │
                                                         (WebSocket + FCM push)
                                                                     ▼
                                                         Alice's OpenHuman client
                                                           (desktop / mobile)
     ◀───────────────────────── her reply streams back ──────────────┘
```

> **OpenHuman 不是什么**：它不是聊天机器人，也不会替你回答。这里没有任何东西会生成回复，每一个回答都来自一个人。它也不是你本地工具的审批关卡，那些工具本来就能在自己的窗口里和你对话。OpenHuman 是通向*另一个人*的线路。

---

## 功能

| | |
|---|---|
| 💬 **单聊和群聊** | 一对一对话，以及支持邀请、`@` 提及和群主设定发言规则的群组 |
| 📎 **文件** | 上传和附带文件（发送方使用 OpenAI/Anthropic Files API）；客户端里有文件库 |
| ⚡ **实时送达** | 通过 WebSocket 推送到客户端，接收方离线时走 Firebase Cloud Messaging，重连后补齐积压消息 |
| 🧹 **协议规整** | 接收方看到的是发送方的原话，而不是对方工具额外包的那一层 |
| 🔑 **一人一把密钥** | 每个可以联系你的人都有自己的密钥：按名字创建，只显示一次，可单独吊销 |
| 🗄️ **持久化** | 生产环境用 PostgreSQL，本地开发用内存存储 |
| 🖥️📱 **全平台** | 同一个 Flutter 客户端覆盖 Windows、macOS、Linux、Android、iOS 和网页 |
| 🧩 **Dart SDK** | `sdks/dart`：用来构建你自己的客户端或集成 |

---

## 下载

客户端安装包由[客户端发布工作流](.github/workflows/client-release.yml)在每个 `client-v*` 标签上构建，发布在 **[Releases 页面](https://github.com/Juwan-Hwang/openhuman/releases)**：

| 平台 | 文件 |
|---|---|
| Windows | `OpenHuman-<version>-windows-x64.zip` |
| macOS | `OpenHuman-<version>-macos.zip` |
| Linux | `OpenHuman-<version>-linux-x64.tar.gz` |
| Android | `OpenHuman-<version>-android-<abi>.apk`（arm64-v8a、armeabi-v7a、x86_64） |
| Web | `OpenHuman-<version>-web.zip` |

iOS / iPadOS 在 [CI](.github/workflows/ci.yml) 中以不签名的方式构建；要装到设备上，请从 `client/` 自行构建。各平台的说明见 [`docs/client.md`](docs/client.md)。

### 托管实例

**`oh.juwanh.com`** 上运行着一个在线服务器：客户端连接 `wss://oh.juwanh.com/ws`，发送方把 `https://oh.juwanh.com/v1` 设为 Base URL。你需要从运营者那里拿到一把密钥。

---

## 协议规整：真正的差异所在

人们会从各种不同的工具联系你，而每个工具都会给消息包上庞大的系统提示词、工具定义和环境信息。**人没办法像大模型那样消化成堆的 token。**

OpenHuman 的服务端核心会在消息到达你的屏幕之前剥掉这层包装，并用真实抓取的请求样本做回归测试。

在线上部署中回放一次**真实的 WorkBuddy 抓包**，实测结果：

| 指标 | 工具发出的原始请求 | 呈现给真人的内容 |
|---|---|---|
| 整个请求体 | 199,861 个字符（声明了 24 个工具） | — |
| 最后一轮用户消息 | 13,131 个字符（`<system-reminder>`、身份文件、记忆提醒） | — |
| **Alice 看到的** | — | **12 个字符**：`请继续完成未完成的任务。` |

这些真实流量抓包放在 `server/observations/`，有意不纳入版本控制（见 `.gitignore`）。

---

## 仓库结构

```
openhuman/
├── protocol/          # Protocol specification (language-agnostic)
├── server/            # Rust + Axum server core
├── client/            # Flutter client (Windows / macOS / Linux / Android / iOS / Web)
├── cli/               # oh-seat terminal client for the answering seat (docs/seat-cli.md)
├── sdks/              # Official SDKs
│   ├── dart/          # Dart SDK          — usable        (91 tests)
│   ├── python/        # Python SDK        — not implemented (placeholder)
│   ├── rust/          # Rust SDK          — not implemented (placeholder)
│   └── typescript/    # TypeScript SDK    — not implemented (placeholder)
├── deploy/            # Docker Compose, K8s manifests, nginx, Anthropic bridge
└── docs/              # Architecture & developer docs
```

---

## 设计原则

- **人就是端点**：真正参与对话的是人，而不是 AI 模型。
- **协议优先**：协议和核心运行时与界面无关。
- **保护注意力**：主时间线上只放干净、人能读的文字；发送方工具的能力清单单独展示。
- **开放生态**：协议由 SDK 驱动，第三方可以构建自己的客户端和集成。目前实际只实现了 Dart SDK，Python、Rust 和 TypeScript 目录还是占位。

---

## 技术栈

| 层 | 技术 |
|---|---|
| API 服务器 | Rust + Axum + Tokio |
| 数据库 | PostgreSQL + SQLx（生产）/ 内存（开发） |
| 实时通道 | WebSocket |
| 客户端 | Flutter + Riverpod + Material 3 + Flyer Chat |
| 认证 | API Key（`Authorization: Bearer`） |
| 部署 | Docker / Kubernetes / nginx（前面是 Cloudflare） |
| 通知 | Firebase Cloud Messaging（手机离线推送） |

---

## 状态

**第 10 阶段：发布加固** ✅（2026-09）

| 能力 | 状态 |
|---|---|
| OpenAI 兼容入口 `/v1/chat/completions`（SSE + 非流式） | ✅ |
| 真人 WebSocket 网关，补发待送消息 | ✅ |
| 多轮回合（`reply.send` → `end.turn`） | ✅ |
| 工具调用回传路径（`tool_calls` → `role: tool`） | ✅ |
| Agent 能力发现（HTTP `tools[]` + WS `capability.manifest`） | ✅ |
| 针对真实工具包装的协议规整 | ✅ |
| PostgreSQL 持久化层 | ✅ |
| Dart SDK：测试 + 更新日志 + CLI 示例 | ✅ |
| Flutter 客户端：桌面、手机、网页 | ✅ |
| 群聊（邀请、`@` 提及、发言规则） | ✅ |
| 文件（上传、附件、文件库） | ✅ |
| FCM 离线推送 | 📱 已配置 Android 通路 |
| Python / Rust / TypeScript SDK | ❌ **未实现**：只有占位目录，没有代码 |
| 非流式请求的异步回复模式 | ✅ `202` + `GET /v1/replies/{id}` |
| 真实工具调用（协议 `tool.invoke` → `tool_calls` 数组） | ✅ |
| 按会话隔离（`(agent, human, session)`） | ✅ |
| API 密钥以 SHA-256 哈希保存（不存明文） | ✅ |
| 按工具规整（WorkBuddy / Trae / Claude Code） | ✅ 识别外层包装，以最新一轮为准 |
| 默认关闭模拟端点 | ✅ `mock_endpoints` 特性或 `OPENHUMAN_MOCK_ENDPOINTS=1` |
| 容忍重复提交 | ✅ 重新提交的回合会取代仍在进行的回合（不返回 `409`；回复发给仍在监听的连接） |
| Kubernetes Helm 生产清单 | 🔜 |

测试套件：**91** 个 Dart SDK 测试、**27** 个 Flutter 组件测试，以及 Rust 服务端测试（单元 + 集成；PostgreSQL 用例需要 `DATABASE_URL`），全部通过。

---

## 已知限制

这些是真实存在的缺口，不是脚注。部署演示以外的任何东西之前，请先读一读。

### 四个 SDK 里有三个是空的

只有 Dart SDK 有可用的逻辑。Python、Rust 和 TypeScript 目录只是占位，没有代码。

### 其他说明

- 回合状态（回复通道、异步调用、出站队列）保存在内存里：重启会丢掉进行中的回合，多副本部署需要会话粘滞。
- 对于无法设置请求头的客户端，WebSocket 握手也接受以查询参数传入的 API 密钥作为后备。请优先使用 `Authorization: Bearer`：查询字符串会泄露到访问日志里。
- 快速反复重连时，WebSocket 握手偶尔会被重置。客户端应带退避地重试。
- `server/observations/` 存放真实抓取的请求，有意不纳入版本控制。

---

## 快速开始

### 连接一个已在运行的实例

如果已经有人为你运行了 OpenHuman，你需要三项设置，主机地址和密钥找对方要：

| 设置 | 值 |
|---|---|
| Base URL | `https://YOUR_HOST/v1` |
| WebSocket | `wss://YOUR_HOST/ws` |
| API Key | `YOUR_KEY` |
| Model | `openhuman-human` |

```bash
curl -N https://YOUR_HOST/v1/chat/completions \
  -H "Authorization: Bearer YOUR_KEY" \
  -H "Content-Type: application/json" \
  -d '{"model":"openhuman-human","messages":[{"role":"user","content":"Hello human!"}],"stream":true}'
```

请求会一直保持打开。在 OpenHuman 客户端里回复后，回答会以 SSE 分块流回来，以 `data: [DONE]` 结束。

### 在本地运行

默认的内存模式下，服务端不依赖任何外部服务：

```powershell
cd server
$env:OPENHUMAN_BACKEND="memory"
$env:OPENHUMAN_PORT="8080"
cargo run
```

然后启动客户端，连接到 `ws://localhost:8080/ws`：

```powershell
cd client
flutter pub get
flutter run -d windows
```

要用 PostgreSQL 持久化，设置 `OPENHUMAN_BACKEND=postgres`，并把 `DATABASE_URL` 指向你的数据库；见 [`server/.env.example`](server/.env.example)。

完整的步骤（包括 Dart SDK 示例）见 [`docs/quickstart.md`](docs/quickstart.md)。

---

## 配置发送方的工具

### 给工具开到它支持的最大上下文窗口

人类端点不会因为你缩小上下文就变快或变便宜，只会丢掉历史。大模型做摘要时可以扔掉前面的轮次照样作答；**人做不到**，因为被扔掉的正是对话本身。如果调用方的客户端在对话中途压缩上下文，另一端的人就会悄无声息地失去压缩前说过的内容，唯一的补救办法是有人手动把上下文贴回去。

把发送方工具的上下文开到客户端和模型支持的最大值（有的话就开 **1M 或 2M token**），并对和 OpenHuman 通话的会话关闭自动压缩 / 自动摘要。

| 要找的设置 | 通常在哪里 |
|---|---|
| 上下文窗口大小 | 模型选择器 /「Max 模式」/「长上下文」开关，或客户端模型配置里的 `contextWindow` |
| 自动压缩 / 自动摘要 | 「压缩对话」阈值、`/compact` 自动化，或会触发摘要的最大上下文设置 |
| 最大输出 token | 留宽一些；人的回复很短，但工具自己的输出不短 |

几点实用建议：

- **你付的不是人的 token 成本。** 工具发来的包装会在送达前被规整掉（进来 199,861 个字符，显示 12 个），所以大上下文花的是模型 token，而不是人的注意力。
- **宁可开新对话，也别压缩。** 对话太长时，换一个新的会话 id（见下文）重新开始，而不是让客户端就地压缩旧对话。服务端按会话保存跨轮次的记录；压缩恰恰会破坏它。
- **改完设置要验证。** 发一段较长的多轮对话，确认对方仍能原样看到前面的轮次。

### 让对话彼此独立

每个请求都由一个三段式的键来划分：**(agent, human, session)**。两个聊天窗口或两个工具如果共用一个键，就会落进同一场对话；给它们不同的键，就彼此隔离，各有各的历史。

会话键按以下顺序确定，先匹配到的为准：

| 来源 | 示例 |
|---|---|
| `X-OpenHuman-Conversation-Id`（或 `X-Conversation-Id`）请求头 | `X-OpenHuman-Conversation-Id: design-review` |
| JSON 请求体里的 `conversation` 字段 | `"conversation": {"id": "design-review"}` |
| `X-OpenHuman-Session-Id`（或 `X-Session-Id`）请求头 | `X-OpenHuman-Session-Id: alice-phone` |
| 请求体里的 `user` 字段 | `"user": "bob"` |
| `metadata.conversation_id` / `metadata.session_id` | `"metadata": {"conversation_id": "design-review"}` |
| 系统提示词的指纹 | 自动生成，同一份系统提示词保持稳定 |
| `default` | 以上都没有时的兜底 |

如果什么都不做，带着同一份系统提示词的请求会落进同一场对话，其余的都共用 `default`，这就是「我的聊天全混在一起了」的原因。解决办法是显式传一个会话 id；凡是有多个聊天窗口的客户端，都建议默认这样做。

```bash
curl -N http://localhost:8080/v1/chat/completions \
  -H "Authorization: Bearer ohk_demo_alice_codex" \
  -H "Content-Type: application/json" \
  -H "X-OpenHuman-Conversation-Id: design-review" \
  -d '{"model":"openhuman-human","messages":[{"role":"user","content":"Got 10 minutes for the API design?"}],"stream":true}'
```

---

## API 一览

### HTTP

| 路由 | 认证 | 用途 |
|---|---|---|
| `POST /v1/chat/completions` | Bearer 密钥 | OpenAI 兼容入口；`stream: true` 时走 SSE |
| `GET /v1/replies/{invocation_id}` | Bearer 密钥 | 长轮询异步回复（`?wait=<秒>`，最多 300） |
| `GET /v1/models` | Bearer 密钥 | 列出当前模型（默认 `openhuman-human`；seat 或 `OPENHUMAN_MODEL` 可以改名） |
| `POST /v1/seat/model-name` | Bearer 密钥（seat） | seat 为调用方看到的模型命名；用户已固定名称时拒绝 |
| `POST/GET /v1/seat/caller-keys`、`DELETE /v1/seat/caller-keys/{id}` | Bearer 密钥（seat） | 给每个人一把专属的调用方密钥：按名字创建（只显示一次）、列出、单独吊销；它只能提问，不能回答 |
| `POST /v1/files` | Bearer 密钥 | 供需要附带文件的调用方使用的 OpenAI/Anthropic Files 上传（multipart） |
| `GET/DELETE /v1/files/{id}`、`GET /v1/files/{id}/content` | Bearer 密钥 | 文件元数据、内容、删除 |
| `GET /health` | 公开 | 存活探针 |
| `GET /ws` | `Authorization: Bearer`（或 `?api_key=`） | 真人 WebSocket 网关 |

非流式请求如果在回复窗口内没有得到真人的回答，会返回 `202 Accepted` 和一个 `invocation_id`；轮询 `GET /v1/replies/{invocation_id}` 获取结果。发送 `X-OpenHuman-Mode: async` 可以直接选择异步，不必等待。

### WebSocket 事件

服务端 → 客户端：`session.connected`、`message.received`、`reply.delivered`、`capability.updated`、`tool.result`、`async.invocation.created`、`error`。

客户端 → 服务端：`reply.send`（可带 `invocation_id`，用来完成一个异步请求）、`presence.update`、`capability.manifest`、`tool.invoke`、`end.turn`。

`tool.invoke` 事件会在 OpenAI 一侧生成真正的 `tool_calls` 数组：`tool_id` 成为函数名，`invocation_id` 成为 OpenAI 的调用 id，这样客户端就能把 `role: tool` 的结果对回原来的调用。

完整的线上协议规范见 [`docs/protocol.md`](docs/protocol.md) 和 [`protocol/`](protocol/)。服务端的环境变量见 [`docs/server-env.md`](docs/server-env.md)，它的 OpenAI 兼容 API 有意与 OpenAI 不同的地方见 [`docs/openai-differences.md`](docs/openai-differences.md)。

---

## 端到端验证

`server/scripts/` 里是对已部署实例使用的在线探测脚本：

| 脚本 | 用途 |
|---|---|
| `e2e_live_demo.py` | 完整闭环：发送方请求 → 真人 WS 回复 → SSE 分块 → `[DONE]` |
| `e2e_normalization_probe.py` | 回放真实抓包，核实真人实际收到的内容 |
| `e2e_size_threshold.py` | 扫描不同的请求体大小，确认送达余量 |
| `e2e_async_toolcall_isolation.py` | 在线探测三项互通修复：异步模式、真实 WS `tool.invoke` → `tool_calls`，以及按会话隔离 |
| `e2e_live_fixes.py` | 在线探测工具结果回写、工具调用附带的说明文字、暂存的回复，以及超过 CDN 空闲超时（约 2 分钟）仍保持的非流式请求 |
| `e2e_session_and_vision.py` | 在线探测跨客户端的对话隔离、说明文字与工具调用合并为一个响应，以及图片输入送达真人 |
| `shot_window.py` | 把客户端窗口截成 PNG（基于 ctypes） |

部署之后要跑的就是 `e2e_async_toolcall_isolation.py`：它通过 WebSocket 网关、用真实的 `tool.invoke` 事件驱动真人一侧，而不是走 `/v1/mock/*`，因为模拟端点会绕过 `parse_reply()`，正是它们掩盖了工具调用被降级的问题。默认连接托管实例：

```powershell
cd server\scripts
python e2e_async_toolcall_isolation.py          # 17 checks
python e2e_async_toolcall_isolation.py http://127.0.0.1:8080 ws://127.0.0.1:8080
```

一次典型的、经过验证的往返大约 **5 秒**完成，包括离线 → 上线的补发路径：没人在线时，服务端会保持回合不断，并告诉发送方接收方不在线；一旦有设备连上，立即把积压的消息送出去。

---

## 许可证

MIT，见 [LICENSE](LICENSE)。

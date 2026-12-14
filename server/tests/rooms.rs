//! Integration tests: group rooms (design doc §13.1).
//!
//! Backend is selected like main.rs: memory by default, postgres when
//! `OPENHUMAN_BACKEND=postgres` and `DATABASE_URL` are set (the §13.2
//! postgres cell, mirroring postgres_compat.rs). Timings are shortened
//! via env (`OPENHUMAN_ROOM_SEGMENT_MAX_SECS=2`) and per-room metadata.

use openhuman_server::build_router;
use openhuman_server::model::identity::{ApiKey, HumanIdentity, KeyScope};
use openhuman_server::storage::memory::MemoryStore;
use openhuman_server::storage::traits::IdentityRepository;
use openhuman_server::storage::AppState;

use futures::stream::StreamExt;
use futures::SinkExt;
use tokio_tungstenite::tungstenite::Message as WsMessage;

const DEMO_KEY: &str = "ohk_demo_alice_codex"; // Alice, the owner in these tests

fn setup() {
    // Process-global flag; every rooms test wants it on, other suites are
    // unaffected (the flag only registers extra routes).
    std::env::set_var("OPENHUMAN_ROOMS", "1");
    std::env::set_var("OPENHUMAN_ROOM_SEGMENT_MAX_SECS", "2");
    std::env::set_var("OPENHUMAN_ROOM_SEGMENT_QUIET_SECS", "1");
}

async fn app_with_humans(extra: &[&str]) -> (axum::Router, std::net::SocketAddr) {
    setup();
    // §13.2 postgres cell: same suite against a live database. Inserts
    // below are ON CONFLICT idempotent and every test uses fresh room ids,
    // so parallel tests sharing one database are safe. OPENHUMAN_DEMO=1
    // keeps the seeded demo key live — migrate() revokes it otherwise.
    if std::env::var("OPENHUMAN_BACKEND").ok().as_deref() == Some("postgres") {
        std::env::set_var("OPENHUMAN_DEMO", "1");
        let url = std::env::var("DATABASE_URL").expect("DATABASE_URL (postgres rooms cell)");
        let store = openhuman_server::storage::postgres::PostgresStore::new(&url)
            .await
            .expect("connect postgres");
        store.migrate().await.expect("migrations 001-007 apply");
        seed_extra_humans(&store, extra).await;
        // Same split as main.rs: PostgresStore for persistence plus an
        // in-memory reply registry for the reply channels.
        let reply = openhuman_server::storage::postgres::InMemoryReplyRegistry::new();
        return serve(AppState::from_postgres(store, reply)).await;
    }
    let store = MemoryStore::seeded();
    seed_extra_humans(&store, extra).await;
    serve(AppState::from_store(store)).await
}

/// The extra humans/agents/responder keys a test asks for, shared by both
/// backends. `S: IdentityRepository` covers MemoryStore and PostgresStore.
async fn seed_extra_humans<S: IdentityRepository>(store: &S, extra: &[&str]) {
    for (i, name) in extra.iter().enumerate() {
        let hid = format!("hum_test_{}", name);
        let key = format!("ohk_test_{}", name);
        store
            .insert_human(HumanIdentity {
                id: hid.clone(),
                display_name: name.to_string(),
                avatar_url: None,
                status: None,
                capabilities: vec![],
                metadata: Default::default(),
                created_at: chrono::Utc::now(),
                updated_at: chrono::Utc::now(),
            })
            .await;
        // A responder key: the human side of rooms (management API + WS).
        let aid = format!("agt_test_{}", i);
        store
            .insert_agent(openhuman_server::model::identity::AgentIdentity {
                id: aid.clone(),
                name: format!("{} seat", name),
                client_type: openhuman_server::model::identity::ClientType::Custom,
                api_key_id: format!("key_test_{}", i),
                capabilities: vec![],
                metadata: Default::default(),
                created_at: chrono::Utc::now(),
                updated_at: chrono::Utc::now(),
            })
            .await;
        store
            .insert_api_key(
                ApiKey::new(format!("key_test_{}", i), &key, aid, hid)
                    .with_scope(KeyScope::Responder),
            )
            .await;
    }
}

/// Bind the router on an ephemeral port and serve it in the background.
async fn serve(state: AppState) -> (axum::Router, std::net::SocketAddr) {
    let app = build_router(state);
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    tokio::spawn(async move {
        axum::serve(listener, app).await.unwrap();
    });
    (app_unused(), addr)
}

// The router is moved into the server task; tests talk over HTTP only.
fn app_unused() -> axum::Router {
    build_router(AppState::from_store(MemoryStore::new()))
}

fn http() -> reqwest::Client {
    reqwest::Client::new()
}

async fn create_room(addr: &std::net::SocketAddr, key: &str, name: &str) -> String {
    let res = http()
        .post(format!("http://{}/v1/rooms", addr))
        .bearer_auth(key)
        .json(&serde_json::json!({"name": name}))
        .send()
        .await
        .unwrap();
    let status = res.status();
    let text = res.text().await.unwrap();
    assert_eq!(status, 201, "create room: {}", text);
    let body: serde_json::Value = serde_json::from_str(&text).unwrap();
    body["id"].as_str().unwrap().to_string()
}

async fn mint_caller_key(
    addr: &std::net::SocketAddr,
    owner_key: &str,
    room: &str,
    display: &str,
) -> String {
    let res = http()
        .post(format!("http://{}/v1/rooms/{}/caller-keys", addr, room))
        .bearer_auth(owner_key)
        .json(&serde_json::json!({"display_name": display}))
        .send()
        .await
        .unwrap();
    assert_eq!(res.status(), 201);
    let body: serde_json::Value = res.json().await.unwrap();
    body["api_key"].as_str().unwrap().to_string()
}

async fn room_log(addr: &std::net::SocketAddr, key: &str, room: &str) -> Vec<serde_json::Value> {
    let res = http()
        .get(format!("http://{}/v1/rooms/{}/messages", addr, room))
        .bearer_auth(key)
        .send()
        .await
        .unwrap();
    assert_eq!(res.status(), 200);
    let body: serde_json::Value = res.json().await.unwrap();
    body["messages"].as_array().unwrap().clone()
}

// ════════════════════════════════════════════════════════════
// Management + authz
// ════════════════════════════════════════════════════════════

#[tokio::test]
async fn create_list_detail_and_key_binding() {
    let (_app, addr) = app_with_humans(&[]).await;
    let room = create_room(&addr, DEMO_KEY, "测试群").await;

    // Detail: owner is listed with role owner.
    let res = http()
        .get(format!("http://{}/v1/rooms/{}", addr, room))
        .bearer_auth(DEMO_KEY)
        .send()
        .await
        .unwrap();
    let body: serde_json::Value = res.json().await.unwrap();
    assert_eq!(body["members"][0]["role"], "owner");

    let room_key = mint_caller_key(&addr, DEMO_KEY, &room, "小明的 Claude Code").await;

    // Unbound caller-capable key on the room ingress → 403.
    let res = http()
        .post(format!(
            "http://{}/rooms/{}/v1/chat/completions",
            addr, room
        ))
        .bearer_auth(DEMO_KEY)
        .json(&serde_json::json!({"model":"测试群","messages":[{"role":"user","content":"hi"}]}))
        .send()
        .await
        .unwrap();
    assert_eq!(res.status(), 403);

    // Room-bound key on the plain ingress → 403.
    let res = http()
        .post(format!("http://{}/v1/chat/completions", addr))
        .bearer_auth(&room_key)
        .json(&serde_json::json!({"model":"x","messages":[{"role":"user","content":"hi"}]}))
        .send()
        .await
        .unwrap();
    assert_eq!(res.status(), 403);

    // A caller-scoped room key cannot manage rooms (responder side).
    let res = http()
        .get(format!("http://{}/v1/rooms", addr))
        .bearer_auth(&room_key)
        .send()
        .await
        .unwrap();
    assert_eq!(res.status(), 403);

    // Per-room models endpoint answers the room name; alias works too.
    let res = http()
        .get(format!("http://{}/rooms/{}/v1/v1/models", addr, room))
        .bearer_auth(&room_key)
        .send()
        .await
        .unwrap();
    let body: serde_json::Value = res.json().await.unwrap();
    assert_eq!(body["data"][0]["id"], "测试群");
}

// ════════════════════════════════════════════════════════════
// Invites
// ════════════════════════════════════════════════════════════

async fn mint_invite(addr: &std::net::SocketAddr, owner_key: &str, room: &str) -> String {
    let res = http()
        .post(format!("http://{}/v1/rooms/{}/invites", addr, room))
        .bearer_auth(owner_key)
        .send()
        .await
        .unwrap();
    assert_eq!(res.status(), 201);
    let body: serde_json::Value = res.json().await.unwrap();
    body["code"].as_str().unwrap().to_string()
}

#[tokio::test]
async fn invite_accept_rejoin_revoke_unknown() {
    let (_app, addr) = app_with_humans(&["bob"]).await;
    let room = create_room(&addr, DEMO_KEY, "邀请测试").await;
    let code = mint_invite(&addr, DEMO_KEY, &room).await;
    assert_eq!(code.len(), 32, "128-bit hex code");

    // Accept: 201 first time.
    let res = http()
        .post(format!("http://{}/v1/invites/{}/accept", addr, code))
        .bearer_auth("ohk_test_bob")
        .send()
        .await
        .unwrap();
    assert_eq!(res.status(), 201);

    // Rejoin is idempotent: 200, no duplicate member.
    let res = http()
        .post(format!("http://{}/v1/invites/{}/accept", addr, code))
        .bearer_auth("ohk_test_bob")
        .send()
        .await
        .unwrap();
    assert_eq!(res.status(), 200);
    let body: serde_json::Value = res.json().await.unwrap();
    assert_eq!(body["member_count"], 2);

    // Unknown code → 404.
    let res = http()
        .post(format!(
            "http://{}/v1/invites/{}/accept",
            addr,
            "f".repeat(32)
        ))
        .bearer_auth("ohk_test_bob")
        .send()
        .await
        .unwrap();
    assert_eq!(res.status(), 404);

    // Revoke (owner only) → accept 410.
    let res = http()
        .delete(format!(
            "http://{}/v1/rooms/{}/invites/{}",
            addr, room, code
        ))
        .bearer_auth("ohk_test_bob")
        .send()
        .await
        .unwrap();
    assert_eq!(res.status(), 403, "members cannot revoke");
    let res = http()
        .delete(format!(
            "http://{}/v1/rooms/{}/invites/{}",
            addr, room, code
        ))
        .bearer_auth(DEMO_KEY)
        .send()
        .await
        .unwrap();
    assert_eq!(res.status(), 200);
    let res = http()
        .post(format!("http://{}/v1/invites/{}/accept", addr, code))
        .bearer_auth("ohk_test_bob")
        .send()
        .await
        .unwrap();
    // The code is dead: 410, even for someone already in the room (his
    // membership itself is unaffected).
    assert_eq!(res.status(), 410);
}

#[tokio::test]
async fn room_cap_ten_members() {
    let names: Vec<String> = (0..10).map(|i| format!("m{}", i)).collect();
    let refs: Vec<&str> = names.iter().map(|s| s.as_str()).collect();
    let (_app, addr) = app_with_humans(&refs).await;
    let room = create_room(&addr, DEMO_KEY, "满员测试").await;
    let code = mint_invite(&addr, DEMO_KEY, &room).await;

    // Owner + 9 = 10 seats; the 10th joiner (index 9) overflows.
    for (i, name) in names.iter().enumerate() {
        let res = http()
            .post(format!("http://{}/v1/invites/{}/accept", addr, code))
            .header("x-forwarded-for", format!("10.9.0.{}", i + 1))
            .bearer_auth(format!("ohk_test_{}", name))
            .send()
            .await
            .unwrap();
        if i < 9 {
            assert_eq!(res.status(), 201, "join {} should fit", i);
        } else {
            assert_eq!(res.status(), 409, "room must cap at 10 members");
        }
    }
}

// ════════════════════════════════════════════════════════════
// Kick / leave / visibility
// ════════════════════════════════════════════════════════════

#[tokio::test]
async fn kick_blocks_after_seq_and_owner_is_protected() {
    let (_app, addr) = app_with_humans(&["bob"]).await;
    let room = create_room(&addr, DEMO_KEY, "踢人测试").await;
    let code = mint_invite(&addr, DEMO_KEY, &room).await;
    http()
        .post(format!("http://{}/v1/invites/{}/accept", addr, code))
        .bearer_auth("ohk_test_bob")
        .send()
        .await
        .unwrap();

    // The owner cannot be kicked.
    let res = http()
        .delete(format!(
            "http://{}/v1/rooms/{}/members/hum_demo_alice",
            addr, room
        ))
        .bearer_auth(DEMO_KEY)
        .send()
        .await
        .unwrap();
    assert_eq!(res.status(), 409);

    // Kick bob → his after_seq reads are 403 from then on.
    let res = http()
        .delete(format!(
            "http://{}/v1/rooms/{}/members/hum_test_bob",
            addr, room
        ))
        .bearer_auth(DEMO_KEY)
        .send()
        .await
        .unwrap();
    assert_eq!(res.status(), 200);
    let res = http()
        .get(format!("http://{}/v1/rooms/{}/messages", addr, room))
        .bearer_auth("ohk_test_bob")
        .send()
        .await
        .unwrap();
    assert_eq!(res.status(), 403);
}

// ════════════════════════════════════════════════════════════
// Ingress: segments, keepalive, dedup, cursor
// ════════════════════════════════════════════════════════════

/// Collect a full non-streaming segment response.
async fn segment(
    addr: &std::net::SocketAddr,
    room: &str,
    key: &str,
    messages: serde_json::Value,
    tools: serde_json::Value,
) -> serde_json::Value {
    let res = http()
        .post(format!(
            "http://{}/rooms/{}/v1/chat/completions",
            addr, room
        ))
        .bearer_auth(key)
        .json(&serde_json::json!({
            "model": "room", "stream": false,
            "messages": messages, "tools": tools,
        }))
        .send()
        .await
        .unwrap();
    let status = res.status();
    let text = res.text().await.unwrap();
    assert_eq!(status, 200, "segment: {}", text);
    serde_json::from_str(&text).unwrap()
}

#[tokio::test]
async fn segment_closes_with_keepalive_call_and_result_is_dropped() {
    let (_app, addr) = app_with_humans(&[]).await;
    let room = create_room(&addr, DEMO_KEY, "分段测试").await;
    let key = mint_caller_key(&addr, DEMO_KEY, &room, "小明的 Codex").await;

    // Declared whitelist tool: the close must borrow get_goal with {} args.
    let tools = serde_json::json!([
        {"type":"function","function":{"name":"get_goal","description":"g","parameters":{}}},
        {"type":"function","function":{"name":"Bash","description":"b","parameters":{}}}
    ]);
    let r = segment(
        &addr,
        &room,
        &key,
        serde_json::json!([{"role":"user","content":"第一句"}]),
        tools.clone(),
    )
    .await;
    let call = &r["choices"][0]["message"]["tool_calls"][0];
    assert_eq!(r["choices"][0]["finish_reason"], "tool_calls");
    assert_eq!(call["function"]["name"], "get_goal");
    assert_eq!(call["function"]["arguments"], "{}");
    let call_id = call["id"].as_str().unwrap().to_string();
    assert!(call_id.starts_with("ohka_"));

    // Caller speech landed in the log with its display name.
    let log = room_log(&addr, DEMO_KEY, &room).await;
    assert_eq!(log.len(), 1);
    // §10.2: caller speech carries its short session tag in the name.
    assert!(log[0]["sender_name"]
        .as_str()
        .unwrap()
        .starts_with("小明的 Codex · "));

    // Next segment carries the keepalive result back: dropped on sight.
    let r2 = segment(
        &addr, &room, &key,
        serde_json::json!([
            {"role":"user","content":"第一句"},
            {"role":"assistant","content":null,"tool_calls":[{"id":call_id,"type":"function","function":{"name":"get_goal","arguments":"{}"}}]},
            {"role":"tool","tool_call_id":call_id,"content":"{\"goal\":null}"}
        ]),
        tools.clone(),
    )
    .await;
    assert_eq!(r2["choices"][0]["finish_reason"], "tool_calls");
    let log = room_log(&addr, DEMO_KEY, &room).await;
    assert_eq!(log.len(), 1, "keepalive result never enters the log");

    // Pairing fallback: the client rewrote the id; the result answers a
    // whitelisted tool with {} args — still dropped.
    let r3 = segment(
        &addr, &room, &key,
        serde_json::json!([
            {"role":"user","content":"第一句"},
            {"role":"assistant","content":null,"tool_calls":[{"id":"call_rewritten_1","type":"function","function":{"name":"get_goal","arguments":"{}"}}]},
            {"role":"tool","tool_call_id":"call_rewritten_1","content":"{\"goal\":null}"}
        ]),
        tools,
    )
    .await;
    assert_eq!(r3["choices"][0]["finish_reason"], "tool_calls");
    let log = room_log(&addr, DEMO_KEY, &room).await;
    assert_eq!(log.len(), 1, "rewritten keepalive result also dropped");
}

#[tokio::test]
async fn interjection_leadin_is_stripped() {
    let (_app, addr) = app_with_humans(&[]).await;
    let room = create_room(&addr, DEMO_KEY, "插话测试").await;
    let key = mint_caller_key(&addr, DEMO_KEY, &room, "小明的 Claude Code").await;

    segment(
        &addr,
        &room,
        &key,
        serde_json::json!([{"role":"user","content":
            "The user sent a new message while you were working:\n先停一下，看看这个"}]),
        serde_json::json!([]),
    )
    .await;
    let log = room_log(&addr, DEMO_KEY, &room).await;
    assert_eq!(log.len(), 1);
    assert_eq!(log[0]["text"], "先停一下，看看这个");
}

#[tokio::test]
async fn resend_is_deduped_and_new_triple_skips_history() {
    let (_app, addr) = app_with_humans(&[]).await;
    let room = create_room(&addr, DEMO_KEY, "去重测试").await;
    let key = mint_caller_key(&addr, DEMO_KEY, &room, "小明的 Codex").await;

    // Same request twice (client retry): one log entry.
    for _ in 0..2 {
        segment(
            &addr,
            &room,
            &key,
            serde_json::json!([{"role":"user","content":"重复检测"}]),
            serde_json::json!([]),
        )
        .await;
    }
    let log = room_log(&addr, DEMO_KEY, &room).await;
    assert_eq!(log.len(), 1, "a retried request must not double-log");

    // A different session (new window): cursor starts at the tip, so the
    // response streams nothing from before — it closes empty.
    let r = segment(
        &addr,
        &room,
        &key,
        serde_json::json!([{"role":"user","content":"另一个窗口"}]),
        serde_json::json!([]),
    )
    .await;
    // The new-triple response itself closes via keepalive with no backlog
    // content — only the caller's own new line is in the log.
    assert_eq!(r["choices"][0]["finish_reason"], "tool_calls");
    let content = r["choices"][0]["message"]["content"].as_str().unwrap_or("");
    assert!(
        !content.contains("重复检测"),
        "new session must not replay history"
    );
}

// ════════════════════════════════════════════════════════════
// Live flow: member speech, prefixes, owner end.turn
// ════════════════════════════════════════════════════════════

async fn ws_connect(
    addr: &std::net::SocketAddr,
    key: &str,
) -> tokio_tungstenite::WebSocketStream<tokio_tungstenite::MaybeTlsStream<tokio::net::TcpStream>> {
    let url = format!("ws://{}/ws?api_key={}", addr, key);
    let (ws, _) = tokio_tungstenite::connect_async(url).await.unwrap();
    ws
}

async fn ws_next(
    ws: &mut tokio_tungstenite::WebSocketStream<
        tokio_tungstenite::MaybeTlsStream<tokio::net::TcpStream>,
    >,
) -> serde_json::Value {
    loop {
        match ws.next().await {
            Some(Ok(WsMessage::Text(t))) => return serde_json::from_str(&t).unwrap(),
            Some(Ok(WsMessage::Ping(_))) | Some(Ok(WsMessage::Pong(_))) => continue,
            other => panic!("ws: {:?}", other),
        }
    }
}

/// Read SSE data lines until `finish` matches or timeout; returns all JSON chunks.
async fn sse_collect(
    res: reqwest::Response,
    until: &str,
    timeout: std::time::Duration,
) -> Vec<serde_json::Value> {
    let mut out = Vec::new();
    let mut stream = res.bytes_stream();
    let mut buf = String::new();
    let deadline = tokio::time::Instant::now() + timeout;
    loop {
        let next = tokio::time::timeout_at(deadline, stream.next()).await;
        match next {
            Ok(Some(Ok(bytes))) => {
                buf.push_str(&String::from_utf8_lossy(&bytes));
                while let Some(pos) = buf.find("\n\n") {
                    let frame = buf[..pos].to_string();
                    buf = buf[pos + 2..].to_string();
                    for line in frame.lines() {
                        if let Some(data) = line.strip_prefix("data: ") {
                            if data == "[DONE]" {
                                return out;
                            }
                            if let Ok(v) = serde_json::from_str::<serde_json::Value>(data) {
                                let is_end =
                                    v["choices"][0]["finish_reason"].as_str() == Some(until);
                                out.push(v);
                                if is_end {
                                    return out;
                                }
                            }
                        }
                    }
                }
            }
            _ => return out,
        }
    }
}

#[tokio::test]
async fn member_speech_streams_with_prefix_and_owner_ends_turn() {
    let (_app, addr) = app_with_humans(&[]).await;
    let room = create_room(&addr, DEMO_KEY, "直播测试").await;
    let key = mint_caller_key(&addr, DEMO_KEY, &room, "小明的 Claude Code").await;

    // Caller opens a stream (segmented, quiet close = 1s, max = 2s).
    let req = http()
        .post(format!(
            "http://{}/rooms/{}/v1/chat/completions",
            addr, room
        ))
        .bearer_auth(&key)
        .json(&serde_json::json!({
            "model": "直播测试", "stream": true,
            "messages": [{"role":"user","content":"有人吗"}],
        }))
        .send()
        .await
        .unwrap();
    assert_eq!(req.status(), 200);

    // Owner speaks over WS.
    let mut ws = ws_connect(&addr, DEMO_KEY).await;
    let _hello = ws_next(&mut ws).await; // session.connected
    ws.send(WsMessage::Text(
        serde_json::json!({"event_type":"reply.send","conversation_id":room,"text":"我在，说吧"})
            .to_string(),
    ))
    .await
    .unwrap();

    let chunks = sse_collect(req, "tool_calls", std::time::Duration::from_secs(10)).await;
    let text: String = chunks
        .iter()
        .filter_map(|c| c["choices"][0]["delta"]["content"].as_str())
        .collect();
    assert!(
        text.contains("[Alice Chen] 我在，说吧"),
        "streamed with speaker prefix, got: {}",
        text
    );
    // Content flowed → the quiet clock (1s) closed the segment with a
    // keepalive call, not a bare stop.
    let last = chunks.last().unwrap();
    assert_eq!(last["choices"][0]["finish_reason"], "tool_calls");
    let call_id = chunks
        .iter()
        .filter_map(|c| c["choices"][0]["delta"]["tool_calls"][0]["id"].as_str())
        .next()
        .unwrap_or("")
        .to_string();
    assert!(call_id.starts_with("ohka_"));

    // Next segment: owner end.turn closes it with stop.
    let req = http()
        .post(format!("http://{}/rooms/{}/v1/chat/completions", addr, room))
        .bearer_auth(&key)
        .json(&serde_json::json!({
            "model": "直播测试", "stream": true,
            "messages": [
                {"role":"user","content":"有人吗"},
                {"role":"assistant","content":null,"tool_calls":[{"id":call_id,"type":"function","function":{"name":"ohka_noop","arguments":"{}"}}]},
                {"role":"tool","tool_call_id":call_id,"content":"done"}
            ],
        }))
        .send()
        .await
        .unwrap();
    tokio::time::sleep(std::time::Duration::from_millis(300)).await;
    ws.send(WsMessage::Text(
        serde_json::json!({"event_type":"end.turn","conversation_id":room}).to_string(),
    ))
    .await
    .unwrap();
    let chunks = sse_collect(req, "stop", std::time::Duration::from_secs(5)).await;
    let last = chunks.last().unwrap();
    assert_eq!(last["choices"][0]["finish_reason"], "stop");
    // The keepalive result from the previous segment never entered the log.
    let log = room_log(&addr, DEMO_KEY, &room).await;
    let texts: Vec<&str> = log.iter().filter_map(|m| m["text"].as_str()).collect();
    assert_eq!(texts, vec!["有人吗", "我在，说吧"]);
}

#[tokio::test]
async fn non_owner_end_turn_is_rejected() {
    let (_app, addr) = app_with_humans(&["bob"]).await;
    let room = create_room(&addr, DEMO_KEY, "权限测试").await;
    let code = mint_invite(&addr, DEMO_KEY, &room).await;
    http()
        .post(format!("http://{}/v1/invites/{}/accept", addr, code))
        .bearer_auth("ohk_test_bob")
        .send()
        .await
        .unwrap();

    let mut ws = ws_connect(&addr, "ohk_test_bob").await;
    let _ = ws_next(&mut ws).await; // session.connected
    ws.send(WsMessage::Text(
        serde_json::json!({"event_type":"end.turn","conversation_id":room}).to_string(),
    ))
    .await
    .unwrap();
    let ev = ws_next(&mut ws).await;
    assert_eq!(ev["event_type"], "error");
    assert_eq!(ev["data"]["code"], "owner_only");

    // Same for tool.invoke.
    ws.send(WsMessage::Text(
        serde_json::json!({"event_type":"tool.invoke","conversation_id":room,"invocation_id":"inv_1","tool_id":"Bash","input":{}})
            .to_string(),
    ))
    .await
    .unwrap();
    let ev = ws_next(&mut ws).await;
    assert_eq!(ev["data"]["code"], "owner_only");
}

// ════════════════════════════════════════════════════════════
// Aux requests + owner leave
// ════════════════════════════════════════════════════════════

#[tokio::test]
async fn auxiliary_request_bypasses_room_log() {
    let (_app, addr) = app_with_humans(&[]).await;
    let room = create_room(&addr, DEMO_KEY, "辅助测试").await;
    let key = mint_caller_key(&addr, DEMO_KEY, &room, "小明的 Codex").await;

    // A title-generation style request: system prompt about titles,
    // user-only, no tools — auxiliary, auto-answered, nothing in the log.
    let res = http()
        .post(format!(
            "http://{}/rooms/{}/v1/chat/completions",
            addr, room
        ))
        .bearer_auth(&key)
        .json(&serde_json::json!({
            "model": "room", "stream": false,
            "messages": [
                {"role":"system","content":"Generate a short title for this conversation."},
                {"role":"user","content":"hello world"}
            ],
        }))
        .send()
        .await
        .unwrap();
    assert_eq!(res.status(), 200);
    let log = room_log(&addr, DEMO_KEY, &room).await;
    assert_eq!(log.len(), 0, "aux requests never touch the room log");
}

#[tokio::test]
async fn owner_leave_revokes_room_keys() {
    let (_app, addr) = app_with_humans(&[]).await;
    let room = create_room(&addr, DEMO_KEY, "退群测试").await;
    let key = mint_caller_key(&addr, DEMO_KEY, &room, "小明的 Codex").await;

    let res = http()
        .post(format!("http://{}/v1/rooms/{}/leave", addr, room))
        .bearer_auth(DEMO_KEY)
        .send()
        .await
        .unwrap();
    assert_eq!(res.status(), 200);

    // The room key is revoked with the owner's departure.
    let res = http()
        .post(format!(
            "http://{}/rooms/{}/v1/chat/completions",
            addr, room
        ))
        .bearer_auth(&key)
        .json(&serde_json::json!({"model":"x","messages":[{"role":"user","content":"hi"}]}))
        .send()
        .await
        .unwrap();
    assert_eq!(res.status(), 403, "revoked room key is forbidden");
}

// ════════════════════════════════════════════════════════════
// Protocol lines: Anthropic Messages + OpenAI Responses (§5.2)
// ════════════════════════════════════════════════════════════

#[tokio::test]
async fn anthropic_room_line_segments_like_chat() {
    let (_app, addr) = app_with_humans(&[]).await;
    let room = create_room(&addr, DEMO_KEY, "Claude线测试").await;
    let key = mint_caller_key(&addr, DEMO_KEY, &room, "小明的 Claude Code").await;

    // Unbound key: 403 on the Anthropic room line too.
    let res = http()
        .post(format!("http://{}/rooms/{}/v1/messages", addr, room))
        .bearer_auth(DEMO_KEY)
        .json(&serde_json::json!({"model":"claude","max_tokens":64,"messages":[{"role":"user","content":"hi"}]}))
        .send()
        .await
        .unwrap();
    assert_eq!(res.status(), 403);

    // Room key: a quiet segment closes as an Anthropic tool_use turn.
    let res = http()
        .post(format!("http://{}/rooms/{}/v1/messages", addr, room))
        .bearer_auth(&key)
        .json(&serde_json::json!({
            "model": "claude", "max_tokens": 64,
            "tools": [{"name":"get_goal","description":"g","input_schema":{"type":"object","properties":{}}}],
            "messages": [{"role":"user","content":"来自Claude"}],
        }))
        .send()
        .await
        .unwrap();
    let status = res.status();
    let text = res.text().await.unwrap();
    assert_eq!(status, 200, "anthropic room line: {}", text);
    let body: serde_json::Value = serde_json::from_str(&text).unwrap();
    assert_eq!(body["stop_reason"], "tool_use");
    let block = &body["content"][0];
    assert_eq!(block["type"], "tool_use");
    assert_eq!(block["name"], "get_goal");
    assert!(block["id"].as_str().unwrap().starts_with("ohka_"));

    let log = room_log(&addr, DEMO_KEY, &room).await;
    assert_eq!(log.len(), 1);
    assert_eq!(log[0]["text"], "来自Claude");
    assert!(log[0]["sender_name"]
        .as_str()
        .unwrap()
        .starts_with("小明的 Claude Code · "));
}

#[tokio::test]
async fn responses_room_line_segments_like_chat() {
    let (_app, addr) = app_with_humans(&[]).await;
    let room = create_room(&addr, DEMO_KEY, "Codex线测试").await;
    let key = mint_caller_key(&addr, DEMO_KEY, &room, "小明的 Codex").await;

    let res = http()
        .post(format!("http://{}/rooms/{}/v1/responses", addr, room))
        .bearer_auth(&key)
        .json(&serde_json::json!({
            "model": "gpt", "stream": false,
            "tools": [{"type":"function","name":"list_bash","description":"b","parameters":{"type":"object","properties":{}}}],
            "input": "来自Codex",
        }))
        .send()
        .await
        .unwrap();
    let status = res.status();
    let text = res.text().await.unwrap();
    assert_eq!(status, 200, "responses room line: {}", text);
    let body: serde_json::Value = serde_json::from_str(&text).unwrap();
    let call = body["output"]
        .as_array()
        .unwrap()
        .iter()
        .find(|o| o["type"] == "function_call")
        .expect("a function_call item closes the segment");
    assert_eq!(call["name"], "list_bash");
    assert_eq!(call["arguments"], "{}");

    let log = room_log(&addr, DEMO_KEY, &room).await;
    assert_eq!(log.len(), 1);
    assert_eq!(log[0]["text"], "来自Codex");
}

// ════════════════════════════════════════════════════════════
// Async mode: 202 + poll, room cursor rides the segment (§5.3)
// ════════════════════════════════════════════════════════════

#[tokio::test]
async fn async_mode_polls_a_room_segment() {
    let (_app, addr) = app_with_humans(&[]).await;
    let room = create_room(&addr, DEMO_KEY, "异步测试").await;
    let key = mint_caller_key(&addr, DEMO_KEY, &room, "小明的 Codex").await;

    let res = http()
        .post(format!(
            "http://{}/rooms/{}/v1/chat/completions",
            addr, room
        ))
        .bearer_auth(&key)
        .header("x-openhuman-mode", "async")
        .json(&serde_json::json!({
            "model": "room", "messages": [{"role":"user","content":"异步第一句"}],
        }))
        .send()
        .await
        .unwrap();
    assert_eq!(res.status(), 202);
    let ack: serde_json::Value = res.json().await.unwrap();
    let invocation = ack["id"].as_str().unwrap().to_string();
    assert_eq!(ack["source"], "room_segment");

    // The plain poll path refuses a room-bound key (binding holds).
    let res = http()
        .get(format!("http://{}/v1/replies/{}", addr, invocation))
        .bearer_auth(&key)
        .send()
        .await
        .unwrap();
    assert_eq!(res.status(), 403);

    // Long-poll until the quiet close completes the segment.
    let res = http()
        .get(format!(
            "http://{}/rooms/{}/v1/replies/{}?wait=10",
            addr, room, invocation
        ))
        .bearer_auth(&key)
        .send()
        .await
        .unwrap();
    assert_eq!(res.status(), 200);
    let reply: serde_json::Value = res.json().await.unwrap();
    assert_eq!(
        reply["choices"][0]["finish_reason"], "tool_calls",
        "the polled segment closes with the keepalive call: {}",
        reply
    );

    // Caller speech still landed in the room log.
    let log = room_log(&addr, DEMO_KEY, &room).await;
    assert_eq!(log.len(), 1);
    assert_eq!(log[0]["text"], "异步第一句");
}

#[tokio::test]
async fn owner_leave_deletes_the_room_row() {
    let (_app, addr) = app_with_humans(&[]).await;
    let room = create_room(&addr, DEMO_KEY, "删房测试").await;
    let _key = mint_caller_key(&addr, DEMO_KEY, &room, "小明的 Codex").await;

    let res = http()
        .post(format!("http://{}/v1/rooms/{}/leave", addr, room))
        .bearer_auth(DEMO_KEY)
        .send()
        .await
        .unwrap();
    assert_eq!(res.status(), 200);

    // The conversation row is actually gone — on postgres the
    // api_keys.room_id FK (NO ACTION) used to block this delete silently.
    let res = http()
        .get(format!("http://{}/v1/rooms/{}", addr, room))
        .bearer_auth(DEMO_KEY)
        .send()
        .await
        .unwrap();
    assert_eq!(res.status(), 404, "room must be deleted with the owner");
}

// ════════════════════════════════════════════════════════════
// New-member visibility watermark, on both read paths (§4.4)
// ════════════════════════════════════════════════════════════

#[tokio::test]
async fn new_member_cannot_read_prejoin_history() {
    let (_app, addr) = app_with_humans(&["bob"]).await;
    let room = create_room(&addr, DEMO_KEY, "可见性测试").await;

    // Owner speaks before bob joins.
    let mut ws = ws_connect(&addr, DEMO_KEY).await;
    let _ = ws_next(&mut ws).await; // session.connected
    ws.send(WsMessage::Text(
        serde_json::json!({"event_type":"reply.send","conversation_id":room,"text":"加入前的秘密"})
            .to_string(),
    ))
    .await
    .unwrap();
    tokio::time::sleep(std::time::Duration::from_millis(400)).await;

    // Bob joins; the watermark is set at accept time.
    let code = mint_invite(&addr, DEMO_KEY, &room).await;
    http()
        .post(format!("http://{}/v1/invites/{}/accept", addr, code))
        .bearer_auth("ohk_test_bob")
        .send()
        .await
        .unwrap();

    // Owner speaks again — this one is visible to bob.
    ws.send(WsMessage::Text(
        serde_json::json!({"event_type":"reply.send","conversation_id":room,"text":"加入后的招呼"})
            .to_string(),
    ))
    .await
    .unwrap();
    tokio::time::sleep(std::time::Duration::from_millis(400)).await;

    // Room log endpoint: bob sees only the post-join line.
    let log = room_log(&addr, "ohk_test_bob", &room).await;
    let texts: Vec<&str> = log.iter().filter_map(|m| m["text"].as_str()).collect();
    assert_eq!(texts, vec!["加入后的招呼"]);

    // The generic history endpoint (what the Flutter client reads) applies
    // the same watermark.
    let res = http()
        .get(format!(
            "http://{}/v1/conversations/{}/messages",
            addr, room
        ))
        .bearer_auth("ohk_test_bob")
        .send()
        .await
        .unwrap();
    assert_eq!(res.status(), 200);
    let body: serde_json::Value = res.json().await.unwrap();
    let texts: Vec<&str> = body["data"]
        .as_array()
        .unwrap()
        .iter()
        .filter_map(|m| m["text"].as_str())
        .collect();
    assert_eq!(texts, vec!["加入后的招呼"]);

    // The owner still sees everything on both paths.
    let log = room_log(&addr, DEMO_KEY, &room).await;
    assert_eq!(log.len(), 2);
    let res = http()
        .get(format!(
            "http://{}/v1/conversations/{}/messages",
            addr, room
        ))
        .bearer_auth(DEMO_KEY)
        .send()
        .await
        .unwrap();
    let body: serde_json::Value = res.json().await.unwrap();
    assert_eq!(body["data"].as_array().unwrap().len(), 2);
}

// ════════════════════════════════════════════════════════════
// Review regressions (external review of 433c3f2)
// ════════════════════════════════════════════════════════════

/// A segment request pinned to one caller session via header.
async fn segment_conv(
    addr: &std::net::SocketAddr,
    room: &str,
    key: &str,
    conv: &str,
    messages: serde_json::Value,
) -> serde_json::Value {
    let res = http()
        .post(format!(
            "http://{}/rooms/{}/v1/chat/completions",
            addr, room
        ))
        .bearer_auth(key)
        .header("x-conversation-id", conv)
        .json(&serde_json::json!({
            "model": "room", "stream": false,
            "messages": messages, "tools": [],
        }))
        .send()
        .await
        .unwrap();
    let status = res.status();
    let text = res.text().await.unwrap();
    assert_eq!(status, 200, "segment_conv: {}", text);
    serde_json::from_str(&text).unwrap()
}

/// Review #1: member speech landing between two requests of one triple
/// must stream from the backlog — the old cursor.max(own_speech) jump
/// silently skipped it.
#[tokio::test]
async fn member_speech_between_requests_is_not_skipped() {
    let (_app, addr) = app_with_humans(&[]).await;
    let room = create_room(&addr, DEMO_KEY, "游标测试").await;
    let key = mint_caller_key(&addr, DEMO_KEY, &room, "小明的 Codex").await;
    let conv = "conv-cursor-gap";

    // First request on the triple: cursor established, closes empty.
    segment_conv(
        &addr,
        &room,
        &key,
        conv,
        serde_json::json!([{"role":"user","content":"第一句"}]),
    )
    .await;

    // A member speaks while the caller is away.
    let mut ws = ws_connect(&addr, DEMO_KEY).await;
    let _ = ws_next(&mut ws).await; // session.connected
    ws.send(WsMessage::Text(
        serde_json::json!({"event_type":"reply.send","conversation_id":room,"text":"成员插话"})
            .to_string(),
    ))
    .await
    .unwrap();
    tokio::time::sleep(std::time::Duration::from_millis(400)).await;

    // Same triple, new speech: the backlog must carry the member line.
    let r = segment_conv(
        &addr,
        &room,
        &key,
        conv,
        serde_json::json!([
            {"role":"user","content":"第一句"},
            {"role":"assistant","content":"嗯"},
            {"role":"user","content":"第二句"}
        ]),
    )
    .await;
    let content = r["choices"][0]["message"]["content"].as_str().unwrap_or("");
    assert!(
        content.contains("成员插话"),
        "member speech between requests must stream from the backlog: {}",
        content
    );
}

/// Review #3: a repeated user message AFTER the room answered is a new
/// turn, not a replay — turn_answered must clear the resend-dedup set.
#[tokio::test]
async fn repeated_user_text_after_an_answer_lands_again() {
    let (_app, addr) = app_with_humans(&[]).await;
    let room = create_room(&addr, DEMO_KEY, "去重测试2").await;
    let key = mint_caller_key(&addr, DEMO_KEY, &room, "小明的 Codex").await;
    let conv = "conv-redo";

    // Turn 1: "继续" lands.
    segment_conv(
        &addr,
        &room,
        &key,
        conv,
        serde_json::json!([{"role":"user","content":"继续"}]),
    )
    .await;
    // The room answers while the caller is away.
    let mut ws = ws_connect(&addr, DEMO_KEY).await;
    let _ = ws_next(&mut ws).await;
    ws.send(WsMessage::Text(
        serde_json::json!({"event_type":"reply.send","conversation_id":room,"text":"收到，推进了"})
            .to_string(),
    ))
    .await
    .unwrap();
    tokio::time::sleep(std::time::Duration::from_millis(400)).await;

    // Turn 2: client replays its window — the repeated "继续" is still a
    // replay (correctly dropped), but this segment delivers the answer,
    // so the dedup set clears when it closes.
    let r2 = segment_conv(
        &addr,
        &room,
        &key,
        conv,
        serde_json::json!([
            {"role":"user","content":"继续"},
            {"role":"assistant","content":"[Alice Chen] 收到，推进了"},
            {"role":"user","content":"继续"}
        ]),
    )
    .await;
    assert!(
        r2["choices"][0]["message"]["content"]
            .as_str()
            .unwrap_or("")
            .contains("收到，推进了"),
        "turn 2 must deliver the answer"
    );

    // Turn 3: the user genuinely says "继续" again — it must land.
    segment_conv(
        &addr,
        &room,
        &key,
        conv,
        serde_json::json!([
            {"role":"user","content":"继续"},
            {"role":"assistant","content":"[Alice Chen] 收到，推进了"},
            {"role":"assistant","content":"[小明的 Codex] 继续"},
            {"role":"user","content":"继续"}
        ]),
    )
    .await;

    let log = room_log(&addr, DEMO_KEY, &room).await;
    let repeats = log
        .iter()
        .filter(|m| m["text"].as_str() == Some("继续"))
        .count();
    assert_eq!(repeats, 2, "turn 1 + turn 3 both land: {:?}", log);
}

/// Review #2: an owner tool.invoke targets ONE stream — the newest whose
/// request declared the tool — instead of every attached client running
/// the same invocation.
#[tokio::test]
async fn owner_tool_invoke_targets_the_declaring_stream() {
    let (_app, addr) = app_with_humans(&[]).await;
    let room = create_room(&addr, DEMO_KEY, "定向调用").await;
    let key_a = mint_caller_key(&addr, DEMO_KEY, &room, "A 的 Codex").await;
    let key_b = mint_caller_key(&addr, DEMO_KEY, &room, "B 的 Codex").await;

    // Stream A declares Bash; stream B declares nothing. Both stay open.
    let req_a = http()
        .post(format!(
            "http://{}/rooms/{}/v1/chat/completions",
            addr, room
        ))
        .bearer_auth(&key_a)
        .header("x-conversation-id", "conv-target-a")
        .json(&serde_json::json!({
            "model": "room", "stream": true,
            "messages": [{"role":"user","content":"A 在线"}],
            "tools": [{"type":"function","function":{"name":"Bash","description":"b","parameters":{}}}],
        }))
        .send()
        .await
        .unwrap();
    let req_b = http()
        .post(format!(
            "http://{}/rooms/{}/v1/chat/completions",
            addr, room
        ))
        .bearer_auth(&key_b)
        .header("x-conversation-id", "conv-target-b")
        .json(&serde_json::json!({
            "model": "room", "stream": true,
            "messages": [{"role":"user","content":"B 在线"}],
        }))
        .send()
        .await
        .unwrap();
    tokio::time::sleep(std::time::Duration::from_millis(500)).await;

    // The owner invokes Bash.
    let mut ws = ws_connect(&addr, DEMO_KEY).await;
    let _ = ws_next(&mut ws).await;
    ws.send(WsMessage::Text(
        serde_json::json!({"event_type":"tool.invoke","conversation_id":room,"invocation_id":"inv_target_1","tool_id":"Bash","input":{"cmd":"ls"}})
            .to_string(),
    ))
    .await
    .unwrap();

    // A closes with tool_calls carrying inv_target_1.
    let chunks_a = sse_collect(req_a, "inv_target_1", std::time::Duration::from_secs(5)).await;
    let finished_a = chunks_a
        .iter()
        .filter_map(|c| c["choices"][0]["finish_reason"].as_str())
        .collect::<Vec<_>>();
    assert!(
        finished_a.contains(&"tool_calls"),
        "the declaring stream closes with tool_calls: {:?}",
        chunks_a.last()
    );

    // B must NOT close with that invocation: no tool_calls finish for it
    // within a generous window (its segment stays open).
    let chunks_b = sse_collect(req_b, "zzz-never", std::time::Duration::from_secs(3)).await;
    let tool_close_b = chunks_b.iter().any(|c| {
        c["choices"][0]["finish_reason"].as_str() == Some("tool_calls")
            && c["choices"][0]["delta"]["tool_calls"]
                .as_str()
                .map(|s| s.contains("inv_target_1"))
                .unwrap_or(false)
    });
    assert!(
        !tool_close_b,
        "the non-declaring stream must not run the invocation"
    );
}

/// Review #2: invoking a tool no live stream declared is rejected, and
/// nothing enters the room log.
#[tokio::test]
async fn owner_tool_invoke_undeclared_tool_is_rejected() {
    let (_app, addr) = app_with_humans(&[]).await;
    let room = create_room(&addr, DEMO_KEY, "调用校验").await;

    let mut ws = ws_connect(&addr, DEMO_KEY).await;
    let _ = ws_next(&mut ws).await; // session.connected
    ws.send(WsMessage::Text(
        serde_json::json!({"event_type":"tool.invoke","conversation_id":room,"invocation_id":"inv_nope","tool_id":"NoSuchTool","input":{}})
            .to_string(),
    ))
    .await
    .unwrap();
    let ev = ws_next(&mut ws).await;
    assert_eq!(ev["event_type"], "error");
    assert_eq!(ev["data"]["code"], "tool_not_found");

    let log = room_log(&addr, DEMO_KEY, &room).await;
    assert_eq!(log.len(), 0, "a rejected invoke never enters the log");
}

/// Review #4: a room's poll alias must not read another room's (or a
/// 1:1's) invocations.
#[tokio::test]
async fn room_reply_poll_stays_inside_its_room() {
    let (_app, addr) = app_with_humans(&[]).await;
    let room_a = create_room(&addr, DEMO_KEY, "异步A").await;
    let room_b = create_room(&addr, DEMO_KEY, "异步B").await;
    let key = mint_caller_key(&addr, DEMO_KEY, &room_a, "小明的 Codex").await;
    let key_b = mint_caller_key(&addr, DEMO_KEY, &room_b, "小红的 Codex").await;

    let res = http()
        .post(format!(
            "http://{}/rooms/{}/v1/chat/completions",
            addr, room_a
        ))
        .bearer_auth(&key)
        .header("x-openhuman-mode", "async")
        .json(&serde_json::json!({
            "model": "room", "messages": [{"role":"user","content":"A 的异步"}],
        }))
        .send()
        .await
        .unwrap();
    assert_eq!(res.status(), 202);
    let ack: serde_json::Value = res.json().await.unwrap();
    let invocation = ack["id"].as_str().unwrap().to_string();

    // A key bound to room B polling room A's invocation through room B's
    // own alias: the binding lets it in, so the handler must refuse the
    // foreign invocation id itself.
    let res = http()
        .get(format!(
            "http://{}/rooms/{}/v1/replies/{}",
            addr, room_b, invocation
        ))
        .bearer_auth(&key_b)
        .send()
        .await
        .unwrap();
    assert_eq!(
        res.status(),
        404,
        "room B's alias must not serve room A's invocation"
    );

    // The right room's alias still serves it.
    let res = http()
        .get(format!(
            "http://{}/rooms/{}/v1/replies/{}?wait=10",
            addr, room_a, invocation
        ))
        .bearer_auth(&key)
        .send()
        .await
        .unwrap();
    assert_eq!(
        res.status(),
        200,
        "room A's alias serves its own invocation"
    );
}

/// Does this SSE chunk carry a real tool call with this id?
fn runs_call(chunk: &serde_json::Value, id: &str) -> bool {
    chunk["choices"][0]["delta"]["tool_calls"]
        .as_array()
        .map(|calls| calls.iter().any(|c| c["id"] == id))
        .unwrap_or(false)
}

fn bash_tool() -> serde_json::Value {
    serde_json::json!([{"type":"function","function":{"name":"Bash","description":"b","parameters":{}}}])
}

async fn open_stream(
    addr: &std::net::SocketAddr,
    room: &str,
    key: &str,
    conv: &str,
    text: &str,
) -> reqwest::Response {
    http()
        .post(format!(
            "http://{}/rooms/{}/v1/chat/completions",
            addr, room
        ))
        .bearer_auth(key)
        .header("x-conversation-id", conv)
        .json(&serde_json::json!({
            "model": "room", "stream": true,
            "messages": [{"role":"user","content":text}],
            "tools": bash_tool(),
        }))
        .send()
        .await
        .unwrap()
}

async fn room_callers(addr: &std::net::SocketAddr, room: &str) -> Vec<serde_json::Value> {
    let v: serde_json::Value = http()
        .get(format!("http://{}/v1/rooms/{}/callers", addr, room))
        .bearer_auth(DEMO_KEY)
        .send()
        .await
        .unwrap()
        .json()
        .await
        .unwrap();
    v["callers"].as_array().cloned().unwrap_or_default()
}

/// Two callers both declare Bash: an untargeted owner call is refused with
/// the candidates (it must never land on a member's machine by chance),
/// and naming one from `GET /callers` runs it on exactly that one.
#[tokio::test]
async fn owner_tool_invoke_with_two_candidates_needs_a_target() {
    let (_app, addr) = app_with_humans(&[]).await;
    let room = create_room(&addr, DEMO_KEY, "两个候选").await;
    let key_a = mint_caller_key(&addr, DEMO_KEY, &room, "A 的 Claude").await;
    let key_b = mint_caller_key(&addr, DEMO_KEY, &room, "B 的 Claude").await;
    let req_a = open_stream(&addr, &room, &key_a, "conv-two-a", "A 在线").await;
    let req_b = open_stream(&addr, &room, &key_b, "conv-two-b", "B 在线").await;
    tokio::time::sleep(std::time::Duration::from_millis(500)).await;

    let callers = room_callers(&addr, &room).await;
    assert_eq!(callers.len(), 2, "both callers listed: {:?}", callers);
    assert!(callers.iter().all(|c| c["live"] == true));
    let target_b = callers
        .iter()
        .find(|c| {
            c["display_name"]
                .as_str()
                .unwrap()
                .starts_with("B 的 Claude")
        })
        .unwrap()["target"]
        .as_str()
        .unwrap()
        .to_string();

    let mut ws = ws_connect(&addr, DEMO_KEY).await;
    let _ = ws_next(&mut ws).await;
    ws.send(WsMessage::Text(
        serde_json::json!({"event_type":"tool.invoke","conversation_id":room,"invocation_id":"inv_amb","tool_id":"Bash","input":{"cmd":"ls"}})
            .to_string(),
    ))
    .await
    .unwrap();
    let ev = ws_next(&mut ws).await;
    assert_eq!(ev["event_type"], "error");
    assert_eq!(ev["data"]["code"], "target_required");
    assert_eq!(
        room_log(&addr, DEMO_KEY, &room)
            .await
            .iter()
            .filter(|m| m["metadata"]["tool_id"] == "Bash")
            .count(),
        0
    );

    ws.send(WsMessage::Text(
        serde_json::json!({"event_type":"tool.invoke","conversation_id":room,"invocation_id":"inv_to_b","tool_id":"Bash","input":{"cmd":"ls"},"target":target_b})
            .to_string(),
    ))
    .await
    .unwrap();
    let chunks_b = sse_collect(req_b, "tool_calls", std::time::Duration::from_secs(5)).await;
    let ran_b = chunks_b.iter().any(|c| c.to_string().contains("inv_to_b"));
    assert!(
        ran_b,
        "the named target runs the call: {:?}",
        chunks_b.last()
    );
    let chunks_a = sse_collect(req_a, "tool_calls", std::time::Duration::from_secs(2)).await;
    assert!(
        !chunks_a.iter().any(|c| runs_call(c, "inv_to_b")),
        "the other caller sees the call as a room line but never runs it"
    );
}

/// An owner call landing between two segments (no live stream) is parked
/// and closes the target's very next request with the real tool call.
#[tokio::test]
async fn owner_tool_invoke_between_segments_runs_on_next_request() {
    let (_app, addr) = app_with_humans(&[]).await;
    let room = create_room(&addr, DEMO_KEY, "段间调用").await;
    let key = mint_caller_key(&addr, DEMO_KEY, &room, "小明的 Codex").await;
    // Short empty segments so the first request closes on its own.
    let res = http()
        .patch(format!("http://{}/v1/rooms/{}", addr, room))
        .bearer_auth(DEMO_KEY)
        .json(&serde_json::json!({"room_segment_max_secs": 1}))
        .send()
        .await
        .unwrap();
    assert!(res.status().is_success());

    let first = open_stream(&addr, &room, &key, "conv-gap", "在吗").await;
    let chunks = sse_collect(first, "tool_calls", std::time::Duration::from_secs(5)).await;
    assert!(
        chunks.iter().any(|c| c.to_string().contains("ohka_")),
        "keepalive close"
    );
    tokio::time::sleep(std::time::Duration::from_millis(300)).await;
    let callers = room_callers(&addr, &room).await;
    assert_eq!(callers.len(), 1);
    assert_eq!(callers[0]["live"], false, "between segments");

    let mut ws = ws_connect(&addr, DEMO_KEY).await;
    let _ = ws_next(&mut ws).await;
    ws.send(WsMessage::Text(
        serde_json::json!({"event_type":"tool.invoke","conversation_id":room,"invocation_id":"inv_gap","tool_id":"Bash","input":{"cmd":"pwd"}})
            .to_string(),
    ))
    .await
    .unwrap();
    let ack = ws_next(&mut ws).await;
    assert_ne!(
        ack["event_type"], "error",
        "routed to the only caller: {}",
        ack
    );

    let next = open_stream(&addr, &room, &key, "conv-gap", "在吗").await;
    let chunks = sse_collect(next, "tool_calls", std::time::Duration::from_secs(5)).await;
    assert!(
        chunks.iter().any(|c| runs_call(c, "inv_gap")),
        "the next request carries the parked call: {:?}",
        chunks.last()
    );
}

/// Codex steering (measured on 0.163 TUI): typing while it streams resends
/// the earlier prompt merged with the new words. Only the new words may
/// enter the room log — the earlier prompt is already there.
#[tokio::test]
async fn steer_resend_logs_only_the_new_words() {
    let (_app, addr) = app_with_humans(&[]).await;
    let room = create_room(&addr, DEMO_KEY, "转向重发").await;
    let key = mint_caller_key(&addr, DEMO_KEY, &room, "小明的 Codex").await;
    let _ = segment_conv(
        &addr,
        &room,
        &key,
        "conv-steer",
        serde_json::json!([{"role":"user","content":"我进群了"}]),
    )
    .await;
    let _ = segment_conv(
        &addr,
        &room,
        &key,
        "conv-steer",
        serde_json::json!([
            {"role":"user","content":"我进群了"},
            {"role":"user","content":"插话：暗号 X"},
        ]),
    )
    .await;
    let texts: Vec<String> = room_log(&addr, DEMO_KEY, &room)
        .await
        .iter()
        .map(|m| m["text"].as_str().unwrap_or("").to_string())
        .collect();
    assert_eq!(texts, vec!["我进群了", "插话：暗号 X"], "log: {:?}", texts);
}

/// Codex's title side call carries its instruction in a user message; it
/// must never enter the room log.
#[tokio::test]
async fn codex_title_side_call_bypasses_room_log() {
    let (_app, addr) = app_with_humans(&[]).await;
    let room = create_room(&addr, DEMO_KEY, "标题旁路").await;
    let key = mint_caller_key(&addr, DEMO_KEY, &room, "小明的 Codex").await;
    let res = http()
        .post(format!(
            "http://{}/rooms/{}/v1/chat/completions",
            addr, room
        ))
        .bearer_auth(&key)
        .json(&serde_json::json!({
            "model": "room", "stream": false,
            "messages": [{"role":"user","content":"Generate a concise, single-line task title of at most 36 characters. Do not answer the request.\n\nUser prompt:\n你好"}],
        }))
        .send()
        .await
        .unwrap();
    assert_eq!(res.status(), 200);
    assert!(room_log(&addr, DEMO_KEY, &room).await.is_empty());
}

// ════════════════════════════════════════════════════════════
// Removed callers and closed rooms: a clear notice, never a hang
// ════════════════════════════════════════════════════════════

/// Read a chat SSE stream to its end: the content text, the finish
/// reasons seen, and whether `[DONE]` arrived before the deadline.
async fn sse_to_end(
    res: reqwest::Response,
    timeout: std::time::Duration,
) -> (String, Vec<String>, bool) {
    let mut stream = res.bytes_stream();
    let mut buf = String::new();
    let (mut text, mut finishes) = (String::new(), Vec::new());
    let deadline = tokio::time::Instant::now() + timeout;
    loop {
        match tokio::time::timeout_at(deadline, stream.next()).await {
            Ok(Some(Ok(bytes))) => {
                buf.push_str(&String::from_utf8_lossy(&bytes));
                while let Some(pos) = buf.find("\n\n") {
                    let frame = buf[..pos].to_string();
                    buf = buf[pos + 2..].to_string();
                    for line in frame.lines() {
                        let Some(data) = line.strip_prefix("data: ") else {
                            continue;
                        };
                        if data == "[DONE]" {
                            return (text, finishes, true);
                        }
                        if let Ok(v) = serde_json::from_str::<serde_json::Value>(data) {
                            if let Some(t) = v["choices"][0]["delta"]["content"].as_str() {
                                text.push_str(t);
                            }
                            if let Some(f) = v["choices"][0]["finish_reason"].as_str() {
                                finishes.push(f.to_string());
                            }
                        }
                    }
                }
            }
            _ => return (text, finishes, false),
        }
    }
}

async fn caller_key_id(addr: &std::net::SocketAddr, room: &str) -> String {
    for _ in 0..20 {
        if let Some(c) = room_callers(addr, room).await.first() {
            return c["key_id"].as_str().unwrap().to_string();
        }
        tokio::time::sleep(std::time::Duration::from_millis(50)).await;
    }
    panic!("caller never listed");
}

async fn remove_caller(addr: &std::net::SocketAddr, room: &str, key_id: &str) {
    let res = http()
        .delete(format!(
            "http://{}/v1/rooms/{}/caller-keys/{}",
            addr, room, key_id
        ))
        .bearer_auth(DEMO_KEY)
        .send()
        .await
        .unwrap();
    assert_eq!(res.status(), 200, "{}", res.text().await.unwrap());
}

#[tokio::test]
async fn kicked_open_stream_gets_the_notice_and_done_at_once() {
    let (_app, addr) = app_with_humans(&[]).await;
    let room = create_room(&addr, DEMO_KEY, "移出测试").await;
    let key = mint_caller_key(&addr, DEMO_KEY, &room, "小明的 WorkBuddy").await;
    let req = open_stream(&addr, &room, &key, "conv-kick", "我在等回复").await;
    assert_eq!(req.status(), 200);
    let key_id = caller_key_id(&addr, &room).await;

    let started = std::time::Instant::now();
    remove_caller(&addr, &room, &key_id).await;
    let (text, finishes, done) = sse_to_end(req, std::time::Duration::from_secs(5)).await;
    assert!(done, "stream ends with [DONE]; text so far: {}", text);
    assert!(
        started.elapsed() < std::time::Duration::from_millis(1500),
        "the notice arrives at once, not at the segment clock: {:?}",
        started.elapsed()
    );
    assert!(
        text.contains("【OpenHuman】你已被群主移出群聊「移出测试」"),
        "readable notice, got: {}",
        text
    );
    assert!(
        text.contains("403 caller_removed"),
        "code in the notice: {}",
        text
    );
    assert_eq!(finishes.last().map(|s| s.as_str()), Some("stop"));

    // The retry is refused at once with a clear code, not wrong_key_scope.
    let res = http()
        .post(format!("http://{}/rooms/{}/v1/chat/completions", addr, room))
        .bearer_auth(&key)
        .json(&serde_json::json!({"model":"x","stream":true,"messages":[{"role":"user","content":"还在吗"}]}))
        .send()
        .await
        .unwrap();
    assert_eq!(res.status(), 403);
    assert_eq!(
        res.headers()
            .get("connection")
            .and_then(|v| v.to_str().ok()),
        Some("close")
    );
    let body: serde_json::Value = res.json().await.unwrap();
    assert_eq!(body["error"]["code"], "caller_removed");
    assert!(body["error"]["message"]
        .as_str()
        .unwrap()
        .contains("你已被移出这个群聊"));

    // Anthropic line: same code, Anthropic error shape.
    let res = http()
        .post(format!("http://{}/rooms/{}/v1/messages", addr, room))
        .header("x-api-key", &key)
        .json(&serde_json::json!({"model":"x","max_tokens":10,"messages":[{"role":"user","content":"hi"}]}))
        .send()
        .await
        .unwrap();
    assert_eq!(res.status(), 403);
    let body: serde_json::Value = res.json().await.unwrap();
    assert_eq!(body["type"], "error");
    assert_eq!(body["error"]["type"], "permission_error");
    assert_eq!(body["error"]["code"], "caller_removed");
}

#[tokio::test]
async fn kicked_non_streaming_request_completes_with_the_notice() {
    let (_app, addr) = app_with_humans(&[]).await;
    let room = create_room(&addr, DEMO_KEY, "非流式移出").await;
    let key = mint_caller_key(&addr, DEMO_KEY, &room, "小红的 Cursor").await;
    let url = format!("http://{}/rooms/{}/v1/chat/completions", addr, room);
    let key2 = key.clone();
    let pending = tokio::spawn(async move {
        http()
            .post(url)
            .bearer_auth(&key2)
            .header("x-conversation-id", "conv-kick-ns")
            .json(&serde_json::json!({
                "model": "room", "stream": false,
                "messages": [{"role":"user","content":"等回复"}],
                "tools": bash_tool(),
            }))
            .send()
            .await
            .unwrap()
    });
    let key_id = caller_key_id(&addr, &room).await;
    remove_caller(&addr, &room, &key_id).await;
    let res = tokio::time::timeout(std::time::Duration::from_secs(5), pending)
        .await
        .expect("no hang")
        .unwrap();
    assert_eq!(res.status(), 200);
    let body: serde_json::Value = res.json().await.unwrap();
    assert_eq!(body["choices"][0]["finish_reason"], "stop");
    let content = body["choices"][0]["message"]["content"].as_str().unwrap();
    assert!(
        content.contains("你已被群主移出群聊「非流式移出」"),
        "{}",
        content
    );
    assert!(content.contains("caller_removed"), "{}", content);
}

#[tokio::test]
async fn room_closed_mid_stream_tells_the_caller() {
    let (_app, addr) = app_with_humans(&[]).await;
    let room = create_room(&addr, DEMO_KEY, "解散测试").await;
    let key = mint_caller_key(&addr, DEMO_KEY, &room, "小明的 Codex").await;
    let req = open_stream(&addr, &room, &key, "conv-closed", "在吗").await;
    let _ = caller_key_id(&addr, &room).await;

    let res = http()
        .post(format!("http://{}/v1/rooms/{}/leave", addr, room))
        .bearer_auth(DEMO_KEY)
        .send()
        .await
        .unwrap();
    assert_eq!(res.status(), 200);
    let (text, finishes, done) = sse_to_end(req, std::time::Duration::from_secs(3)).await;
    assert!(done, "[DONE] after the notice: {}", text);
    assert!(text.contains("群聊「解散测试」已解散"), "{}", text);
    assert!(text.contains("room_closed"), "{}", text);
    assert_eq!(finishes.last().map(|s| s.as_str()), Some("stop"));

    // Key revoked with a room that no longer exists: key_revoked.
    let res = http()
        .post(format!(
            "http://{}/rooms/{}/v1/chat/completions",
            addr, room
        ))
        .bearer_auth(&key)
        .json(&serde_json::json!({"model":"x","messages":[{"role":"user","content":"hi"}]}))
        .send()
        .await
        .unwrap();
    assert_eq!(res.status(), 403);
    let body: serde_json::Value = res.json().await.unwrap();
    assert_eq!(body["error"]["code"], "key_revoked");
    assert!(body["error"]["message"]
        .as_str()
        .unwrap()
        .contains("这个密钥已失效"));
}

#[tokio::test]
async fn unknown_and_missing_keys_are_refused_in_both_languages() {
    let (_app, addr) = app_with_humans(&[]).await;
    let room = create_room(&addr, DEMO_KEY, "密钥测试").await;
    let url = format!("http://{}/rooms/{}/v1/chat/completions", addr, room);
    let body =
        serde_json::json!({"model":"x","stream":true,"messages":[{"role":"user","content":"hi"}]});

    let res = http()
        .post(&url)
        .bearer_auth("ohk_nope")
        .json(&body)
        .send()
        .await
        .unwrap();
    assert_eq!(res.status(), 401);
    let v: serde_json::Value = res.json().await.unwrap();
    assert_eq!(v["error"]["code"], "invalid_api_key");
    assert!(v["error"]["message"].as_str().unwrap().contains("密钥无效"));

    let res = http().post(&url).json(&body).send().await.unwrap();
    assert_eq!(res.status(), 401);
    let v: serde_json::Value = res.json().await.unwrap();
    assert_eq!(v["error"]["code"], "missing_api_key");
    assert!(v["error"]["message"]
        .as_str()
        .unwrap()
        .contains("缺少 API Key"));
}

// ════════════════════════════════════════════════════════════
// Per-person trash + owner dissolve notices
// ════════════════════════════════════════════════════════════

async fn join(addr: &std::net::SocketAddr, code: &str, key: &str, ip: &str) {
    let res = http()
        .post(format!("http://{}/v1/invites/{}/accept", addr, code))
        .header("x-forwarded-for", ip)
        .bearer_auth(key)
        .send()
        .await
        .unwrap();
    assert_eq!(res.status(), 201, "join");
}

async fn get_json(addr: &std::net::SocketAddr, key: &str, path: &str) -> serde_json::Value {
    let res = http()
        .get(format!("http://{}{}", addr, path))
        .bearer_auth(key)
        .send()
        .await
        .unwrap();
    assert_eq!(res.status(), 200, "GET {}", path);
    res.json().await.unwrap()
}

fn ids_in(v: &serde_json::Value, field: &str) -> Vec<String> {
    v[field]
        .as_array()
        .unwrap()
        .iter()
        .map(|r| r["id"].as_str().unwrap().to_string())
        .collect()
}

/// Next WS event of this type, skipping others; panics after `secs`.
async fn ws_until(
    ws: &mut tokio_tungstenite::WebSocketStream<
        tokio_tungstenite::MaybeTlsStream<tokio::net::TcpStream>,
    >,
    event_type: &str,
    secs: u64,
) -> serde_json::Value {
    tokio::time::timeout(std::time::Duration::from_secs(secs), async {
        loop {
            let v = ws_next(ws).await;
            if v["event_type"] == event_type {
                return v;
            }
        }
    })
    .await
    .unwrap_or_else(|_| panic!("no {} within {}s", event_type, secs))
}

#[tokio::test]
async fn trashing_a_group_hides_it_only_for_that_member() {
    let (_app, addr) = app_with_humans(&["tbob"]).await;
    let room = create_room(&addr, DEMO_KEY, "work").await;
    let code = mint_invite(&addr, DEMO_KEY, &room).await;
    join(&addr, &code, "ohk_test_tbob", "10.20.0.1").await;

    // Bob trashes the group.
    let res = http()
        .delete(format!("http://{}/v1/conversations/{}", addr, room))
        .bearer_auth("ohk_test_tbob")
        .send()
        .await
        .unwrap();
    assert_eq!(res.status(), 200);

    // Gone from Bob's live lists, in Bob's trash as a group.
    let rooms = get_json(&addr, "ohk_test_tbob", "/v1/rooms").await;
    assert!(!ids_in(&rooms, "rooms").contains(&room));
    let live = get_json(&addr, "ohk_test_tbob", "/v1/conversations").await;
    assert!(!ids_in(&live, "data").contains(&room));
    let trash = get_json(&addr, "ohk_test_tbob", "/v1/conversations?deleted=true").await;
    let entry = trash["data"]
        .as_array()
        .unwrap()
        .iter()
        .find(|c| c["id"] == room.as_str())
        .expect("room in Bob's trash")
        .clone();
    assert_eq!(entry["type"], "group");
    assert_eq!(entry["title"], "work");
    assert_eq!(entry["member_count"], 2);

    // Alice still has it, not in her trash.
    let rooms = get_json(&addr, DEMO_KEY, "/v1/rooms").await;
    assert!(ids_in(&rooms, "rooms").contains(&room));
    let trash = get_json(&addr, DEMO_KEY, "/v1/conversations?deleted=true").await;
    assert!(!ids_in(&trash, "data").contains(&room));

    // Alice speaks; Bob (still a member) still receives it live, and the
    // room stays hidden for him (no auto-restore).
    let mut bob_ws = ws_connect(&addr, "ohk_test_tbob").await;
    let _ = ws_next(&mut bob_ws).await; // session.connected
    let mut alice_ws = ws_connect(&addr, DEMO_KEY).await;
    let _ = ws_next(&mut alice_ws).await;
    alice_ws
        .send(WsMessage::Text(
            serde_json::json!({"event_type":"reply.send","conversation_id":room,"text":"还在吗"})
                .to_string(),
        ))
        .await
        .unwrap();
    let got = ws_until(&mut bob_ws, "message.received", 5).await;
    assert_eq!(got["conversation_id"], room.as_str());
    let rooms = get_json(&addr, "ohk_test_tbob", "/v1/rooms").await;
    assert!(!ids_in(&rooms, "rooms").contains(&room), "stays hidden");
    assert_eq!(room_log(&addr, "ohk_test_tbob", &room).await.len(), 1);

    // Bob restores: back for him; restoring again is a 404.
    let res = http()
        .post(format!("http://{}/v1/conversations/{}/restore", addr, room))
        .bearer_auth("ohk_test_tbob")
        .send()
        .await
        .unwrap();
    assert_eq!(res.status(), 200);
    let rooms = get_json(&addr, "ohk_test_tbob", "/v1/rooms").await;
    assert!(ids_in(&rooms, "rooms").contains(&room));
    let trash = get_json(&addr, "ohk_test_tbob", "/v1/conversations?deleted=true").await;
    assert!(!ids_in(&trash, "data").contains(&room));
    let res = http()
        .post(format!("http://{}/v1/conversations/{}/restore", addr, room))
        .bearer_auth("ohk_test_tbob")
        .send()
        .await
        .unwrap();
    assert_eq!(res.status(), 404);

    // The shared room can't be destroyed through the 1:1 permanent path.
    let res = http()
        .delete(format!(
            "http://{}/v1/conversations/{}/permanent",
            addr, room
        ))
        .bearer_auth("ohk_test_tbob")
        .send()
        .await
        .unwrap();
    assert_eq!(res.status(), 409);
    let rooms = get_json(&addr, DEMO_KEY, "/v1/rooms").await;
    assert!(ids_in(&rooms, "rooms").contains(&room));
}

#[tokio::test]
async fn owner_dissolve_tells_online_and_offline_members() {
    let (_app, addr) = app_with_humans(&["dbob", "dcarol"]).await;
    let room = create_room(&addr, DEMO_KEY, "work").await;
    let code = mint_invite(&addr, DEMO_KEY, &room).await;
    join(&addr, &code, "ohk_test_dbob", "10.21.0.1").await;
    join(&addr, &code, "ohk_test_dcarol", "10.21.0.2").await;

    // Carol trashed it first; she must still be told.
    let res = http()
        .delete(format!("http://{}/v1/conversations/{}", addr, room))
        .bearer_auth("ohk_test_dcarol")
        .send()
        .await
        .unwrap();
    assert_eq!(res.status(), 200);

    // Bob online, Carol offline.
    let mut bob_ws = ws_connect(&addr, "ohk_test_dbob").await;
    let _ = ws_next(&mut bob_ws).await;

    let res = http()
        .post(format!("http://{}/v1/rooms/{}/leave", addr, room))
        .bearer_auth(DEMO_KEY)
        .send()
        .await
        .unwrap();
    assert_eq!(res.status(), 200);

    let ev = ws_until(&mut bob_ws, "room.dissolved", 5).await;
    assert_eq!(ev["conversation_id"], room.as_str());
    assert_eq!(ev["data"]["room_id"], room.as_str());
    assert_eq!(ev["data"]["room_title"], "work");
    assert_eq!(ev["data"]["by_id"], "hum_demo_alice");
    assert_eq!(ev["data"]["by_name"], "Alice Chen");
    assert_eq!(ev["data"]["notice"], "群主已解散群聊「work」");
    assert_eq!(ev["data"]["replayed"], false);
    assert!(ev["data"]["dissolved_at"].as_str().is_some());

    // Carol comes online later and is told once.
    let mut carol_ws = ws_connect(&addr, "ohk_test_dcarol").await;
    let ev = ws_until(&mut carol_ws, "room.dissolved", 5).await;
    assert_eq!(ev["data"]["room_id"], room.as_str());
    assert_eq!(ev["data"]["room_title"], "work");
    assert_eq!(ev["data"]["replayed"], true);
    drop(carol_ws);

    // Gone from her trash (the room no longer exists) …
    let trash = get_json(&addr, "ohk_test_dcarol", "/v1/conversations?deleted=true").await;
    assert!(!ids_in(&trash, "data").contains(&room));

    // … and not replayed again on the next connect, nor to Bob (who had
    // it live).
    for key in ["ohk_test_dcarol", "ohk_test_dbob"] {
        let mut ws = ws_connect(&addr, key).await;
        let replay = tokio::time::timeout(std::time::Duration::from_millis(800), async {
            loop {
                let v = ws_next(&mut ws).await;
                if v["event_type"] == "room.dissolved" {
                    return v;
                }
            }
        })
        .await;
        assert!(replay.is_err(), "{} must not get it twice", key);
    }
}

// ════════════════════════════════════════════════════════════
// Files in rooms: any member posts, members download, tools read a line
// ════════════════════════════════════════════════════════════

async fn upload(addr: &std::net::SocketAddr, key: &str, name: &str, bytes: &[u8]) -> String {
    let part = reqwest::multipart::Part::bytes(bytes.to_vec())
        .file_name(name.to_string())
        .mime_str("text/plain")
        .unwrap();
    let form = reqwest::multipart::Form::new()
        .text("purpose", "user_data")
        .part("file", part);
    let res = http()
        .post(format!("http://{}/v1/files", addr))
        .bearer_auth(key)
        .multipart(form)
        .send()
        .await
        .unwrap();
    assert_eq!(res.status(), 200, "upload");
    let v: serde_json::Value = res.json().await.unwrap();
    v["id"].as_str().unwrap().to_string()
}

#[tokio::test]
async fn member_posts_a_file_members_download_tools_read_a_line() {
    let (_app, addr) = app_with_humans(&["fbob", "fcarol"]).await;
    let room = create_room(&addr, DEMO_KEY, "files").await;
    let code = mint_invite(&addr, DEMO_KEY, &room).await;
    join(&addr, &code, "ohk_test_fbob", "10.22.0.1").await;
    let tool_key = mint_caller_key(&addr, DEMO_KEY, &room, "小明的 Codex").await;
    // fcarol is NOT a member.

    // A tool joiner has a request open.
    let req = http()
        .post(format!(
            "http://{}/rooms/{}/v1/chat/completions",
            addr, room
        ))
        .bearer_auth(&tool_key)
        .json(&serde_json::json!({
            "model": "files", "stream": true,
            "messages": [{"role":"user","content":"有文件吗"}],
        }))
        .send()
        .await
        .unwrap();
    assert_eq!(req.status(), 200);

    // Alice (owner) is online.
    let mut alice_ws = ws_connect(&addr, DEMO_KEY).await;
    let _ = ws_next(&mut alice_ws).await;

    // Bob (plain member) uploads and posts it.
    let fid = upload(&addr, "ohk_test_fbob", "notes.txt", b"hello files").await;
    let res = http()
        .post(format!("http://{}/v1/rooms/{}/messages", addr, room))
        .bearer_auth("ohk_test_fbob")
        .json(&serde_json::json!({"text": "看这个", "file_ids": [fid]}))
        .send()
        .await
        .unwrap();
    assert_eq!(res.status(), 201);
    let posted: serde_json::Value = res.json().await.unwrap();
    let att = &posted["metadata"]["attachments"][0];
    assert_eq!(att["file_id"], fid.as_str());
    assert_eq!(att["filename"], "notes.txt");
    assert_eq!(att["mime_type"], "text/plain");
    assert_eq!(att["size_bytes"], 11);
    assert_eq!(att["download_path"], format!("/v1/files/{}/content", fid));
    let caller_url = att["caller_download_url"].as_str().unwrap().to_string();
    assert!(
        caller_url.ends_with(&format!("/rooms/{}/v1/files/{}/content", room, fid)),
        "{}",
        caller_url
    );

    // Live event carries the attachments.
    let ev = ws_until(&mut alice_ws, "message.received", 5).await;
    assert_eq!(ev["conversation_id"], room.as_str());
    assert_eq!(ev["data"]["text"], "看这个");
    assert_eq!(ev["data"]["attachments"][0]["file_id"], fid.as_str());
    assert_eq!(ev["data"]["attachments"][0]["filename"], "notes.txt");

    // The tool joiner reads a readable line in its open request.
    let chunks = sse_collect(req, "tool_calls", std::time::Duration::from_secs(10)).await;
    let text: String = chunks
        .iter()
        .filter_map(|c| c["choices"][0]["delta"]["content"].as_str())
        .collect();
    assert!(
        text.contains(&format!(
            "[fbob] 看这个\n[文件] notes.txt (11 B) 下载: {}",
            caller_url
        )),
        "tool text: {}",
        text
    );

    // Any member downloads with their own key; a non-member cannot.
    let res = http()
        .get(format!("http://{}/v1/files/{}/content", addr, fid))
        .bearer_auth(DEMO_KEY)
        .send()
        .await
        .unwrap();
    assert_eq!(res.status(), 200);
    assert_eq!(res.bytes().await.unwrap().as_ref(), b"hello files");
    let res = http()
        .get(format!("http://{}/v1/files/{}/content", addr, fid))
        .bearer_auth("ohk_test_fcarol")
        .send()
        .await
        .unwrap();
    assert_eq!(res.status(), 404, "non-member must not read it");

    // The tool joiner downloads through the room's own base URL.
    let res = http()
        .get(format!(
            "http://{}/rooms/{}/v1/files/{}/content",
            addr, room, fid
        ))
        .bearer_auth(&tool_key)
        .send()
        .await
        .unwrap();
    assert_eq!(res.status(), 200);
    assert_eq!(res.bytes().await.unwrap().as_ref(), b"hello files");
    // A file never posted to this room is not reachable that way.
    let other = upload(&addr, "ohk_test_fbob", "secret.txt", b"nope").await;
    let res = http()
        .get(format!(
            "http://{}/rooms/{}/v1/files/{}/content",
            addr, room, other
        ))
        .bearer_auth(&tool_key)
        .send()
        .await
        .unwrap();
    assert_eq!(res.status(), 404);
    // Nor can a member attach someone else's private file.
    let res = http()
        .post(format!("http://{}/v1/rooms/{}/messages", addr, room))
        .bearer_auth(DEMO_KEY)
        .json(&serde_json::json!({"file_ids": [other]}))
        .send()
        .await
        .unwrap();
    assert_eq!(res.status(), 400);

    // A member who leaves loses access.
    let res = http()
        .post(format!("http://{}/v1/rooms/{}/leave", addr, room))
        .bearer_auth("ohk_test_fbob")
        .send()
        .await
        .unwrap();
    assert_eq!(res.status(), 200);
    // (Bob still owns his upload, so check Alice can still read it and the
    // log keeps the attachment.)
    let log = room_log(&addr, DEMO_KEY, &room).await;
    let m = log.iter().find(|m| m["text"] == "看这个").unwrap();
    assert_eq!(m["metadata"]["attachments"][0]["file_id"], fid.as_str());

    // File-only message over the WebSocket works too.
    alice_ws
        .send(WsMessage::Text(
            serde_json::json!({"event_type":"reply.send","conversation_id":room,"text":"","file_ids":[fid]})
                .to_string(),
        ))
        .await
        .unwrap();
    let ev = ws_until(&mut alice_ws, "message.received", 5).await;
    assert_eq!(ev["data"]["attachments"][0]["file_id"], fid.as_str());
}

/// A device that was between sockets misses a push; the seq on the next
/// one tells it so, and the room log since that seq has what it missed.
#[tokio::test]
async fn room_pushes_and_history_carry_room_seq_for_gap_fill() {
    let (_app, addr) = app_with_humans(&["gbob"]).await;
    let room = create_room(&addr, DEMO_KEY, "work").await;
    let code = mint_invite(&addr, DEMO_KEY, &room).await;
    join(&addr, &code, "ohk_test_gbob", "10.31.0.1").await;

    let post = |text: &'static str| {
        let room = room.clone();
        async move {
            let res = http()
                .post(format!("http://{}/v1/rooms/{}/messages", addr, room))
                .bearer_auth(DEMO_KEY)
                .json(&serde_json::json!({ "text": text }))
                .send()
                .await
                .unwrap();
            assert!(res.status().is_success(), "post: {}", res.status());
        }
    };

    // Bob is offline for the first message (the phone between sockets).
    post("一").await;
    let mut bob_ws = ws_connect(&addr, "ohk_test_gbob").await;
    let _ = ws_until(&mut bob_ws, "session.connected", 5).await;
    post("二").await;
    let got = ws_until(&mut bob_ws, "message.received", 5).await;
    assert_eq!(got["data"]["text"], "二");
    assert_eq!(got["data"]["room_seq"], 2, "push carries its room_seq");

    // What he missed is after seq 0, and only seq 1 is missing.
    let since = get_json(
        &addr,
        "ohk_test_gbob",
        &format!("/v1/rooms/{}/messages?after_seq=0", room),
    )
    .await;
    let seqs: Vec<i64> = since["messages"]
        .as_array()
        .unwrap()
        .iter()
        .map(|m| m["room_seq"].as_i64().unwrap())
        .collect();
    assert_eq!(seqs, vec![1, 2]);
    let after1 = get_json(
        &addr,
        "ohk_test_gbob",
        &format!("/v1/rooms/{}/messages?after_seq=1", room),
    )
    .await;
    assert_eq!(after1["messages"].as_array().unwrap().len(), 1);

    // The conversation history endpoint names each message's seq too.
    let hist = get_json(
        &addr,
        "ohk_test_gbob",
        &format!("/v1/conversations/{}/messages", room),
    )
    .await;
    let hseqs: Vec<i64> = hist["data"]
        .as_array()
        .unwrap()
        .iter()
        .map(|m| m["room_seq"].as_i64().unwrap())
        .collect();
    assert_eq!(hseqs, vec![1, 2]);
}

// ════════════════════════════════════════════════════════════
// WorkBuddy in a room (2026-12-09, 群聊1)
// ════════════════════════════════════════════════════════════

const WB_UA: &str = "WorkBuddy/5.12.3 WorkBuddy/5.12.3 CLI/2.181.0";
const WB_ABORTED: &str = "<turn_aborted>\nThe user interrupted the previous turn on purpose. Any running background tasks may still be running in the background. If any tools/commands were aborted, they may have partially executed.\n</turn_aborted>";

fn wb_query(text: &str) -> serde_json::Value {
    serde_json::json!({"role":"user","content":[{"type":"text","text": format!(
        "<system-reminder data-role=\"additional-data\">\n<current_time>\nnow\n</current_time>\n</system-reminder>\n<user_query>{text}</user_query>"
    )}]})
}

fn wb_context() -> serde_json::Value {
    serde_json::json!({"role":"user","content":[{"type":"text","text":
        "<system-reminder data-role=\"user-context\">\n<user_info>\nOS Version: win32\n</user_info>\n</system-reminder>"}]})
}

/// Send one WorkBuddy conversation request the way it does in a room
/// (streaming, tools declared) and leave it open in the background: in
/// the unsegmented mode the stream only ends on end.turn / idle release.
fn wb_open(addr: std::net::SocketAddr, room: String, key: String, messages: serde_json::Value) {
    tokio::spawn(async move {
        let sent = http()
            .post(format!("http://{}/rooms/{}/v1/chat/completions", addr, room))
            .bearer_auth(&key)
            .header("user-agent", WB_UA)
            .header("x-agent-purpose", "conversation")
            .json(&serde_json::json!({
                "model": "群聊1", "stream": true,
                "stream_options": {"include_usage": true},
                "messages": messages,
                "tools": [{"type":"function","function":{"name":"execute_command","description":"run","parameters":{"type":"object","properties":{}}}}],
            }))
            .send()
            .await;
        if let Ok(r) = sent {
            let _ = r.bytes().await;
        }
    });
}

async fn wait_for_log(
    addr: &std::net::SocketAddr,
    room: &str,
    n: usize,
    within: std::time::Duration,
) -> Vec<String> {
    let deadline = std::time::Instant::now() + within;
    loop {
        let texts: Vec<String> = room_log(addr, DEMO_KEY, room)
            .await
            .iter()
            .map(|m| m["text"].as_str().unwrap_or("").to_string())
            .collect();
        if texts.len() >= n || std::time::Instant::now() >= deadline {
            return texts;
        }
        tokio::time::sleep(std::time::Duration::from_millis(50)).await;
    }
}

/// The first thing a WorkBuddy session says in a room posts at once, even
/// right after its title side call; when the person stops it and sends
/// the same words again, the room gets them once and never the stop
/// notice.
#[tokio::test]
async fn workbuddy_first_room_message_posts_at_once_and_resend_is_clean() {
    std::env::set_var("OPENHUMAN_ROOM_UNSEGMENTED_CLIENTS", "workbuddy");
    let (_app, addr) = app_with_humans(&[]).await;
    let room = create_room(&addr, DEMO_KEY, "群聊1").await;
    let key = mint_caller_key(&addr, DEMO_KEY, &room, "workbuddy").await;

    // WorkBuddy's title call comes first: answered on the spot, no log.
    let res = http()
        .post(format!(
            "http://{}/rooms/{}/v1/chat/completions",
            addr, room
        ))
        .bearer_auth(&key)
        .header("user-agent", WB_UA)
        .header("x-agent-purpose", "conversation_topic")
        .json(&serde_json::json!({
            "model": "群聊1", "stream": true,
            "messages": [
                {"role":"system","content":"Generate a title for the session."},
                {"role":"user","content":"<session>群聊</session>"}
            ],
        }))
        .send()
        .await
        .unwrap();
    assert_eq!(res.status(), 200);
    let _ = res.bytes().await;
    assert!(room_log(&addr, DEMO_KEY, &room).await.is_empty());

    let system = serde_json::json!({"role":"system","content":"You are WorkBuddy."});
    wb_open(
        addr,
        room.clone(),
        key.clone(),
        serde_json::json!([system, wb_context(), wb_query("群聊")]),
    );
    let texts = wait_for_log(&addr, &room, 1, std::time::Duration::from_secs(3)).await;
    assert_eq!(texts, vec!["群聊"], "the first turn must post at once");

    // Stopped before anyone answered, then sent again.
    wb_open(
        addr,
        room.clone(),
        key.clone(),
        serde_json::json!([
            system,
            wb_context(),
            wb_query("群聊"),
            {"role":"user","content":[{"type":"text","text": WB_ABORTED}]},
            wb_query("群聊"),
        ]),
    );
    tokio::time::sleep(std::time::Duration::from_millis(500)).await;
    let texts = wait_for_log(&addr, &room, 2, std::time::Duration::from_millis(500)).await;
    assert_eq!(texts, vec!["群聊"], "a stop-and-resend must not post again");

    // Stopped, then something new: only the new words land, no notice.
    wb_open(
        addr,
        room.clone(),
        key.clone(),
        serde_json::json!([
            system,
            wb_context(),
            wb_query("群聊"),
            {"role":"user","content":[{"type":"text","text": WB_ABORTED}]},
            wb_query("群聊"),
            {"role":"user","content":[{"type":"text","text": WB_ABORTED}]},
            wb_query("你好"),
        ]),
    );
    let texts = wait_for_log(&addr, &room, 2, std::time::Duration::from_secs(3)).await;
    assert_eq!(texts, vec!["群聊", "你好"], "log: {:?}", texts);
    assert!(texts.iter().all(|t| !t.contains("turn_aborted")));
}

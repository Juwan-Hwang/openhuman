//! Auxiliary requests (a caller tool's session-title call) are answered by
//! the server itself and never reach the human as a conversation.
//!
//! Regression for the launch-film capture (2026-12-09): Claude Code 2.1.306
//! and 2.1.337 send a title request with every first message. It was marked
//! auxiliary but still delivered to Alice as a second conversation from the
//! same caller, which the client opened first; her reply went to the title
//! call while the real question kept waiting.

use futures::stream::StreamExt;
use openhuman_server::build_router;
use openhuman_server::storage::memory::MemoryStore;
use openhuman_server::storage::AppState;
use serde_json::{json, Value};
use tokio_tungstenite::tungstenite::Message as WsMessage;

const DEMO_KEY: &str = "ohk_demo_alice_codex";

type Ws =
    tokio_tungstenite::WebSocketStream<tokio_tungstenite::MaybeTlsStream<tokio::net::TcpStream>>;

/// Next `message.received` within `ms`, skipping every other event.
async fn next_received(ws: &mut Ws, ms: u64) -> Option<Value> {
    let deadline = tokio::time::Instant::now() + std::time::Duration::from_millis(ms);
    loop {
        let left = deadline.saturating_duration_since(tokio::time::Instant::now());
        match tokio::time::timeout(left, ws.next()).await {
            Err(_) => return None,
            Ok(Some(Ok(WsMessage::Text(t)))) => {
                let v: Value = serde_json::from_str(&t).unwrap();
                if v["event_type"] == "message.received" {
                    return Some(v);
                }
            }
            Ok(Some(Ok(_))) => continue,
            _ => return None,
        }
    }
}

/// Claude Code's title call, as it sends it (Anthropic Messages API).
fn claude_code_title_call(text: &str) -> Value {
    json!({
        "model": "openhuman-human",
        "max_tokens": 32000,
        "stream": false,
        "tools": [],
        "system": [
            {"type": "text", "text": "You are Claude Code, Anthropic's official CLI for Claude."},
            {"type": "text", "text": "You are naming a coding session so the user can pick it out of a long list of sessions. The title is a name for what the session is about."}
        ],
        "output_config": {"format": {"type": "json_schema", "schema": {
            "type": "object", "properties": {"title": {"type": "string"}},
            "required": ["title"], "additionalProperties": false}}},
        "messages": [{"role": "user", "content": [{"type": "text",
            "text": format!("<session>\n{text}\n</session>\n\nWrite the title in the predominant language of the session.")}]}]
    })
}

#[tokio::test]
async fn title_call_is_answered_locally_and_never_reaches_the_human() {
    let app = build_router(AppState::from_store(MemoryStore::seeded()));
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    tokio::spawn(async move { axum::serve(listener, app).await.unwrap() });

    // Alice's client is online.
    let (mut ws, _) =
        tokio_tungstenite::connect_async(format!("ws://{addr}/ws?api_key={DEMO_KEY}"))
            .await
            .unwrap();

    let http = reqwest::Client::new();
    let r = http
        .post(format!("http://{addr}/v1/messages"))
        .header("x-api-key", DEMO_KEY)
        .header("anthropic-version", "2023-06-01")
        .header("user-agent", "claude-cli/2.1.337 (external, cli)")
        .json(&claude_code_title_call(
            "Alice, got 10 minutes to look at the API design before 5?",
        ))
        .send()
        .await
        .unwrap();
    assert!(r.status().is_success(), "status {}", r.status());
    let body: Value = r.json().await.unwrap();
    let text = body["content"][0]["text"]
        .as_str()
        .unwrap_or_default()
        .to_string();
    let title: Value = serde_json::from_str(&text).expect("title is JSON");
    // Deterministic, mechanical: the first words of what was typed.
    assert_eq!(title, json!({"title": "Alice, got 10 minutes to"}));

    // Nothing reached Alice.
    assert!(
        next_received(&mut ws, 600).await.is_none(),
        "the title call must not be delivered to the human"
    );

    // The real message still is, as the one conversation.
    let chat = tokio::spawn({
        let http = http.clone();
        async move {
            http.post(format!("http://{addr}/v1/chat/completions"))
                .bearer_auth(DEMO_KEY)
                .json(&json!({"model": "openhuman-human", "stream": true,
                    "messages": [{"role": "user", "content": "Alice, got 10 minutes to look at the API design before 5?"}]}))
                .send()
                .await
                .unwrap()
        }
    });
    let got = next_received(&mut ws, 3000)
        .await
        .expect("real message delivered");
    assert_eq!(
        got["data"]["text"],
        "Alice, got 10 minutes to look at the API design before 5?"
    );
    chat.abort();
}

#[tokio::test]
async fn codex_title_call_is_answered_locally() {
    let app = build_router(AppState::from_store(MemoryStore::seeded()));
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    tokio::spawn(async move { axum::serve(listener, app).await.unwrap() });
    let (mut ws, _) =
        tokio_tungstenite::connect_async(format!("ws://{addr}/ws?api_key={DEMO_KEY}"))
            .await
            .unwrap();
    let r: Value = reqwest::Client::new()
        .post(format!("http://{addr}/v1/chat/completions"))
        .bearer_auth(DEMO_KEY)
        .json(&json!({"model": "openhuman-human", "messages": [{"role": "user",
            "content": "Generate a concise, single-line task title for this request.\n\nIs the staging deploy still waiting on your review?"}]}))
        .send()
        .await
        .unwrap()
        .json()
        .await
        .unwrap();
    assert_eq!(
        r["choices"][0]["message"]["content"],
        "Is the staging deploy still"
    );
    assert!(next_received(&mut ws, 600).await.is_none());
}

/// Only side calls the server can recognise (titles, suggestion lists) are
/// answered locally. A one-shot request for structured output that is not
/// one of them may be exactly what the caller wants a person to answer: it
/// reaches the human, and is never answered with a made-up value.
#[tokio::test]
async fn other_structured_requests_still_reach_the_human() {
    let app = build_router(AppState::from_store(MemoryStore::seeded()));
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    tokio::spawn(async move { axum::serve(listener, app).await.unwrap() });
    let (mut ws, _) =
        tokio_tungstenite::connect_async(format!("ws://{addr}/ws?api_key={DEMO_KEY}"))
            .await
            .unwrap();
    let ask = tokio::spawn(async move {
        reqwest::Client::new()
            .post(format!("http://{addr}/v1/chat/completions"))
            .bearer_auth(DEMO_KEY)
            .json(&json!({"model": "openhuman-human", "stream": true,
                "response_format": {"type": "json_schema", "json_schema": {"name": "review",
                    "schema": {"type": "object", "properties": {
                        "approve": {"type": "boolean"}, "reason": {"type": "string"}},
                        "required": ["approve", "reason"]}}},
                "messages": [{"role": "user", "content": "Can the staging deploy ship today?"}]}))
            .send()
            .await
            .unwrap()
    });
    let got = next_received(&mut ws, 3000)
        .await
        .expect("a structured request that is not a title reaches the human");
    assert_eq!(got["data"]["text"], "Can the staging deploy ship today?");
    ask.abort();
}

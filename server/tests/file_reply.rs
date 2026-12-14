//! A 1:1 reply can carry files at any time (not only API media tasks):
//! the seat attaches already-uploaded `file_ids`, the tool side reads
//! `[文件] 名称 (大小) 下载: <url>` lines in the reply text, and that URL
//! works with the tool side's own key (a different agent than the
//! uploader).

use openhuman_server::build_router;
use openhuman_server::model::identity::{
    AgentIdentity, ApiKey, ClientType, HumanIdentity, KeyScope,
};
use openhuman_server::storage::memory::MemoryStore;
use openhuman_server::storage::traits::IdentityRepository;
use openhuman_server::storage::AppState;
use serde_json::Value;

const CALLER: &str = "ohk_demo_alice_codex"; // Alice's tool (agent agt_demo…)
const SEAT: &str = "ohk_test_alice_seat"; // Alice's client, another agent
const STRANGER: &str = "ohk_test_mallory";

fn all_convs(v: &Value, out: &mut Vec<String>) {
    match v {
        Value::Object(m) => {
            if let Some(Value::String(s)) = m.get("conversation_id") {
                out.push(s.clone());
            }
            for x in m.values() {
                all_convs(x, out);
            }
        }
        Value::Array(a) => a.iter().for_each(|x| all_convs(x, out)),
        _ => {}
    }
}

async fn seed(store: &MemoryStore) {
    let now = chrono::Utc::now();
    store
        .insert_agent(AgentIdentity {
            id: "agt_test_seat".into(),
            name: "Alice seat".into(),
            client_type: ClientType::Custom,
            api_key_id: "key_test_seat".into(),
            capabilities: vec![],
            metadata: Default::default(),
            created_at: now,
            updated_at: now,
        })
        .await;
    store
        .insert_api_key(
            ApiKey::new("key_test_seat", SEAT, "agt_test_seat", "hum_demo_alice")
                .with_scope(KeyScope::Responder),
        )
        .await;
    store
        .insert_human(HumanIdentity {
            id: "hum_test_mallory".into(),
            display_name: "Mallory".into(),
            avatar_url: None,
            status: None,
            capabilities: vec![],
            metadata: Default::default(),
            created_at: now,
            updated_at: now,
        })
        .await;
    store
        .insert_agent(AgentIdentity {
            id: "agt_test_mallory".into(),
            name: "Mallory tool".into(),
            client_type: ClientType::Custom,
            api_key_id: "key_test_mallory".into(),
            capabilities: vec![],
            metadata: Default::default(),
            created_at: now,
            updated_at: now,
        })
        .await;
    store
        .insert_api_key(ApiKey::new(
            "key_test_mallory",
            STRANGER,
            "agt_test_mallory",
            "hum_test_mallory",
        ))
        .await;
}

#[tokio::test]
async fn one_to_one_reply_carries_a_file_the_tool_can_download() {
    std::env::set_var("NO_PROXY", "127.0.0.1,localhost");
    let store = MemoryStore::seeded();
    seed(&store).await;
    let app = build_router(AppState::from_store(store));
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap().to_string();
    tokio::spawn(async move {
        axum::serve(listener, app).await.unwrap();
    });
    let client = reqwest::Client::builder().no_proxy().build().unwrap();

    // The tool asks something ordinary (a chat turn, not a media task).
    let (c2, a2) = (client.clone(), addr.clone());
    let ask = tokio::spawn(async move {
        c2.post(format!("http://{a2}/v1/chat/completions"))
            .bearer_auth(CALLER)
            .json(&serde_json::json!({
                "model": "human", "user": "file-reply-test",
                "messages": [{"role":"user","content":"把报告发我"}],
            }))
            .send()
            .await
            .unwrap()
            .json::<Value>()
            .await
            .unwrap()
    });

    // The seat sees the turn.
    let mut conv = None;
    for _ in 0..40 {
        let r: Value = client
            .get(format!("http://{addr}/v1/seat/inbox?wait=1"))
            .bearer_auth(SEAT)
            .send()
            .await
            .unwrap()
            .json()
            .await
            .unwrap();
        let mut convs = Vec::new();
        all_convs(&r, &mut convs);
        if let Some(c) = convs.into_iter().next() {
            conv = Some(c);
            break;
        }
    }
    let conv = conv.expect("seat never saw the turn");

    // The seat uploads a file with its own key and attaches it.
    let part = reqwest::multipart::Part::bytes(b"report body".to_vec())
        .file_name("report.txt")
        .mime_str("text/plain")
        .unwrap();
    let up: Value = client
        .post(format!("http://{addr}/v1/files"))
        .bearer_auth(SEAT)
        .multipart(reqwest::multipart::Form::new().part("file", part))
        .send()
        .await
        .unwrap()
        .json()
        .await
        .unwrap();
    let fid = up["id"].as_str().unwrap().to_string();

    // Before it is attached, the tool's key cannot read the seat's file.
    let r = client
        .get(format!("http://{addr}/v1/files/{fid}/content"))
        .bearer_auth(CALLER)
        .send()
        .await
        .unwrap();
    assert_eq!(r.status().as_u16(), 404);

    let r = client
        .post(format!("http://{addr}/v1/seat/reply"))
        .bearer_auth(SEAT)
        .json(&serde_json::json!({
            "conversation_id": conv, "text": "给你", "file_ids": [fid], "end_turn": true,
        }))
        .send()
        .await
        .unwrap();
    assert_eq!(r.status().as_u16(), 200);

    let answer = tokio::time::timeout(std::time::Duration::from_secs(10), ask)
        .await
        .expect("caller answered")
        .unwrap();
    let content = answer["choices"][0]["message"]["content"]
        .as_str()
        .unwrap_or_default()
        .to_string();
    let expected_url = format!("http://{addr}/v1/files/{fid}/content");
    assert!(
        content.contains(&format!(
            "给你\n[文件] report.txt (11 B) 下载: {expected_url}"
        )),
        "caller saw: {content}"
    );

    // The tool downloads with its own key; a stranger cannot.
    let r = client
        .get(&expected_url)
        .bearer_auth(CALLER)
        .send()
        .await
        .unwrap();
    assert_eq!(r.status().as_u16(), 200);
    assert_eq!(r.bytes().await.unwrap().as_ref(), b"report body");
    let r = client
        .get(&expected_url)
        .bearer_auth(STRANGER)
        .send()
        .await
        .unwrap();
    assert_eq!(r.status().as_u16(), 404);
}

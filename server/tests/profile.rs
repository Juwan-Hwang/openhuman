//! `/v1/me`: a human reads and edits their own profile; other members of
//! their rooms see the change (room detail + a `profile.updated` push).
//! Also: the seat's own key can use its file library (`/v1/files`).

use futures::stream::StreamExt;
use openhuman_server::build_router;
use openhuman_server::model::identity::{
    AgentIdentity, ApiKey, ClientType, HumanIdentity, KeyScope,
};
use openhuman_server::storage::memory::MemoryStore;
use openhuman_server::storage::traits::IdentityRepository;
use openhuman_server::storage::AppState;
use serde_json::{json, Value};
use tokio_tungstenite::tungstenite::Message as WsMessage;

const SEAT: &str = "ohk_demo_alice_codex"; // legacy "both" key of hum_demo_alice
const BOB: &str = "ohk_profile_bob"; // responder key of hum_profile_bob

/// A 1x1 PNG.
const PNG: &[u8] = &[
    0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
    0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
    0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
    0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
    0x42, 0x60, 0x82,
];

/// Memory by default; the live database when `OPENHUMAN_BACKEND=postgres`.
async fn serve() -> String {
    std::env::set_var("OPENHUMAN_ROOMS", "1");
    if std::env::var("OPENHUMAN_BACKEND").ok().as_deref() == Some("postgres") {
        std::env::set_var("OPENHUMAN_DEMO", "1");
        let url = std::env::var("DATABASE_URL").expect("DATABASE_URL (postgres cell)");
        let store = openhuman_server::storage::postgres::PostgresStore::new(&url)
            .await
            .expect("connect postgres");
        store.migrate().await.expect("migrations apply");
        // A suite that migrated without OPENHUMAN_DEMO earlier in this run
        // leaves the demo seat revoked; this suite needs it live.
        sqlx::query("UPDATE api_keys SET scope = 'both' WHERE id = 'key_demo_001'")
            .execute(store.pool())
            .await
            .expect("re-arm demo key");
        seed_bob(&store).await;
        let reply = openhuman_server::storage::postgres::InMemoryReplyRegistry::new();
        return listen(AppState::from_postgres(store, reply)).await;
    }
    let store = MemoryStore::seeded();
    seed_bob(&store).await;
    listen(AppState::from_store(store)).await
}

async fn seed_bob<S: IdentityRepository>(store: &S) {
    let now = chrono::Utc::now();
    store
        .insert_human(HumanIdentity {
            id: "hum_profile_bob".into(),
            display_name: "Bob".into(),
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
            id: "agt_profile_bob".into(),
            name: "Bob seat".into(),
            client_type: ClientType::Custom,
            api_key_id: "key_profile_bob".into(),
            capabilities: vec![],
            metadata: Default::default(),
            created_at: now,
            updated_at: now,
        })
        .await;
    store
        .insert_api_key(
            ApiKey::new("key_profile_bob", BOB, "agt_profile_bob", "hum_profile_bob")
                .with_scope(KeyScope::Responder),
        )
        .await;
}

async fn listen(state: AppState) -> String {
    let app = build_router(state);
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    tokio::spawn(async move {
        axum::serve(listener, app).await.unwrap();
    });
    format!("{addr}")
}

fn http() -> reqwest::Client {
    reqwest::Client::new()
}

async fn caller_key(addr: &str) -> String {
    let r = http()
        .post(format!("http://{addr}/v1/seat/caller-keys"))
        .bearer_auth(SEAT)
        .json(&json!({"name": "林晓"}))
        .send()
        .await
        .unwrap();
    assert_eq!(r.status(), 201);
    let v: Value = r.json().await.unwrap();
    v["api_key"].as_str().unwrap().to_string()
}

#[tokio::test]
async fn me_reads_and_edits_only_the_keys_own_human() {
    let addr = serve().await;

    let r = http()
        .get(format!("http://{addr}/v1/me"))
        .bearer_auth(BOB)
        .send()
        .await
        .unwrap();
    assert_eq!(r.status(), 200);
    let me: Value = r.json().await.unwrap();
    assert_eq!(me["id"], "hum_profile_bob");
    assert_eq!(me["display_name"], "Bob");
    assert!(me["avatar_url"].is_null());

    // Rename + title.
    let r = http()
        .patch(format!("http://{addr}/v1/me"))
        .bearer_auth(BOB)
        .json(&json!({"display_name": "  鲍勃  ", "title": "设计师"}))
        .send()
        .await
        .unwrap();
    assert_eq!(r.status(), 200);
    let me: Value = r.json().await.unwrap();
    assert_eq!(me["display_name"], "鲍勃");
    assert_eq!(me["title"], "设计师");

    // Cannot target someone else: the id is not an editable field.
    let r = http()
        .patch(format!("http://{addr}/v1/me"))
        .bearer_auth(BOB)
        .json(&json!({"id": "hum_demo_alice", "display_name": "x"}))
        .send()
        .await
        .unwrap();
    assert_eq!(r.status(), 400);
    let alice: Value = http()
        .get(format!("http://{addr}/v1/me"))
        .bearer_auth(SEAT)
        .send()
        .await
        .unwrap()
        .json()
        .await
        .unwrap();
    assert_eq!(alice["id"], "hum_demo_alice");
    assert_ne!(alice["display_name"], "x");

    // Validation.
    for bad in [
        json!({"display_name": ""}),
        json!({"display_name": "n".repeat(41)}),
        json!({"avatar_url": "http://insecure.example/a.png"}),
        json!({"bio": "b".repeat(281)}),
    ] {
        let r = http()
            .patch(format!("http://{addr}/v1/me"))
            .bearer_auth(BOB)
            .json(&bad)
            .send()
            .await
            .unwrap();
        assert_eq!(r.status(), 400, "{bad}");
    }

    // A caller key (the person calling the human) may not read or edit them.
    let ck = caller_key(&addr).await;
    let r = http()
        .get(format!("http://{addr}/v1/me"))
        .bearer_auth(&ck)
        .send()
        .await
        .unwrap();
    assert_eq!(r.status(), 403);
    let r = http()
        .patch(format!("http://{addr}/v1/me"))
        .bearer_auth(&ck)
        .json(&json!({"display_name": "hijack"}))
        .send()
        .await
        .unwrap();
    assert_eq!(r.status(), 403);

    // No key, bad key.
    let r = http()
        .get(format!("http://{addr}/v1/me"))
        .send()
        .await
        .unwrap();
    assert_eq!(r.status(), 401);
    let r = http()
        .get(format!("http://{addr}/v1/me"))
        .bearer_auth("ohk_nope")
        .send()
        .await
        .unwrap();
    assert_eq!(r.status(), 401);
}

#[tokio::test]
async fn avatar_upload_is_served_publicly_and_replaced() {
    let addr = serve().await;

    // Not an image.
    let r = http()
        .post(format!("http://{addr}/v1/me/avatar"))
        .bearer_auth(BOB)
        .body("hello")
        .send()
        .await
        .unwrap();
    assert_eq!(r.status(), 415);

    let r = http()
        .post(format!("http://{addr}/v1/me/avatar"))
        .bearer_auth(BOB)
        .header("content-type", "image/png")
        .body(PNG.to_vec())
        .send()
        .await
        .unwrap();
    assert_eq!(r.status(), 200);
    let me: Value = r.json().await.unwrap();
    let url = me["avatar_url"].as_str().unwrap().to_string();
    assert!(url.starts_with("/v1/avatars/file-"), "{url}");

    // Anyone loads it without a key.
    let r = http()
        .get(format!("http://{addr}{url}"))
        .send()
        .await
        .unwrap();
    assert_eq!(r.status(), 200);
    assert_eq!(r.headers()["content-type"], "image/png");
    assert_eq!(r.bytes().await.unwrap().as_ref(), PNG);

    // A second upload replaces it and drops the old file.
    let me: Value = http()
        .post(format!("http://{addr}/v1/me/avatar"))
        .bearer_auth(BOB)
        .body(PNG.to_vec())
        .send()
        .await
        .unwrap()
        .json()
        .await
        .unwrap();
    let url2 = me["avatar_url"].as_str().unwrap().to_string();
    assert_ne!(url, url2);
    let r = http()
        .get(format!("http://{addr}{url}"))
        .send()
        .await
        .unwrap();
    assert_eq!(r.status(), 404);

    // An https URL is also accepted; DELETE goes back to the default.
    let me: Value = http()
        .patch(format!("http://{addr}/v1/me"))
        .bearer_auth(BOB)
        .json(&json!({"avatar_url": "https://example.com/bob.png"}))
        .send()
        .await
        .unwrap()
        .json()
        .await
        .unwrap();
    assert_eq!(me["avatar_url"], "https://example.com/bob.png");
    let me: Value = http()
        .delete(format!("http://{addr}/v1/me/avatar"))
        .bearer_auth(BOB)
        .send()
        .await
        .unwrap()
        .json()
        .await
        .unwrap();
    assert!(me["avatar_url"].is_null());

    // Callers cannot mint public avatar files through /v1/files.
    let ck = caller_key(&addr).await;
    let form = reqwest::multipart::Form::new()
        .text("purpose", "avatar")
        .part(
            "file",
            reqwest::multipart::Part::bytes(PNG.to_vec()).file_name("a.png"),
        );
    let r = http()
        .post(format!("http://{addr}/v1/files"))
        .bearer_auth(&ck)
        .multipart(form)
        .send()
        .await
        .unwrap();
    assert_eq!(r.status(), 400);

    // Ordinary files are not served on the avatar route.
    let form = reqwest::multipart::Form::new().part(
        "file",
        reqwest::multipart::Part::bytes(PNG.to_vec()).file_name("a.png"),
    );
    let f: Value = http()
        .post(format!("http://{addr}/v1/files"))
        .bearer_auth(&ck)
        .multipart(form)
        .send()
        .await
        .unwrap()
        .json()
        .await
        .unwrap();
    let r = http()
        .get(format!(
            "http://{addr}/v1/avatars/{}",
            f["id"].as_str().unwrap()
        ))
        .send()
        .await
        .unwrap();
    assert_eq!(r.status(), 404);
}

#[tokio::test]
async fn room_members_see_the_new_name_and_get_a_push() {
    let addr = serve().await;

    // Alice makes a room, Bob joins.
    let room: Value = http()
        .post(format!("http://{addr}/v1/rooms"))
        .bearer_auth(SEAT)
        .json(&json!({"name": "资料测试"}))
        .send()
        .await
        .unwrap()
        .json()
        .await
        .unwrap();
    let room = room["id"].as_str().unwrap().to_string();
    let inv: Value = http()
        .post(format!("http://{addr}/v1/rooms/{room}/invites"))
        .bearer_auth(SEAT)
        .send()
        .await
        .unwrap()
        .json()
        .await
        .unwrap();
    let r = http()
        .post(format!(
            "http://{addr}/v1/invites/{}/accept",
            inv["code"].as_str().unwrap()
        ))
        .bearer_auth(BOB)
        .send()
        .await
        .unwrap();
    assert_eq!(r.status(), 201);

    // Alice listens.
    let (mut ws, _) = tokio_tungstenite::connect_async(format!("ws://{addr}/ws?api_key={SEAT}"))
        .await
        .unwrap();

    // Bob renames himself and sets a face.
    let r = http()
        .patch(format!("http://{addr}/v1/me"))
        .bearer_auth(BOB)
        .json(&json!({"display_name": "鲍勃", "avatar_url": "https://example.com/b.png"}))
        .send()
        .await
        .unwrap();
    assert_eq!(r.status(), 200);

    // Alice gets profile.updated for Bob on the room channel.
    let got = tokio::time::timeout(std::time::Duration::from_secs(5), async {
        loop {
            match ws.next().await {
                Some(Ok(WsMessage::Text(t))) => {
                    let v: Value = serde_json::from_str(&t).unwrap();
                    if v["event_type"] == "profile.updated" {
                        return v;
                    }
                }
                Some(Ok(_)) => continue,
                other => panic!("ws: {other:?}"),
            }
        }
    })
    .await
    .expect("profile.updated within 5s");
    assert_eq!(got["conversation_id"], room.as_str());
    assert_eq!(got["data"]["human_id"], "hum_profile_bob");
    assert_eq!(got["data"]["display_name"], "鲍勃");
    assert_eq!(got["data"]["avatar_url"], "https://example.com/b.png");

    // The room detail shows it too.
    let detail: Value = http()
        .get(format!("http://{addr}/v1/rooms/{room}"))
        .bearer_auth(SEAT)
        .send()
        .await
        .unwrap()
        .json()
        .await
        .unwrap();
    let bob = detail["members"]
        .as_array()
        .unwrap()
        .iter()
        .find(|m| m["participant_id"] == "hum_profile_bob")
        .unwrap()
        .clone();
    assert_eq!(bob["display_name"], "鲍勃");
    assert_eq!(bob["avatar_url"], "https://example.com/b.png");
}

#[tokio::test]
async fn the_seat_key_can_use_its_file_library() {
    let addr = serve().await;

    // Responder key: list, upload, meta, content, delete.
    let r = http()
        .get(format!("http://{addr}/v1/files"))
        .bearer_auth(BOB)
        .send()
        .await
        .unwrap();
    assert_eq!(r.status(), 200, "{}", r.text().await.unwrap());
    let form = reqwest::multipart::Form::new().part(
        "file",
        reqwest::multipart::Part::bytes(b"hi".to_vec()).file_name("a.txt"),
    );
    let f: Value = http()
        .post(format!("http://{addr}/v1/files"))
        .bearer_auth(BOB)
        .multipart(form)
        .send()
        .await
        .unwrap()
        .json()
        .await
        .unwrap();
    let id = f["id"].as_str().unwrap().to_string();
    let r = http()
        .get(format!("http://{addr}/v1/files/{id}"))
        .bearer_auth(BOB)
        .send()
        .await
        .unwrap();
    assert_eq!(r.status(), 200);
    let r = http()
        .get(format!("http://{addr}/v1/files/{id}/content"))
        .bearer_auth(BOB)
        .send()
        .await
        .unwrap();
    assert_eq!(r.bytes().await.unwrap().as_ref(), b"hi");
    let list: Value = http()
        .get(format!("http://{addr}/v1/files"))
        .bearer_auth(BOB)
        .send()
        .await
        .unwrap()
        .json()
        .await
        .unwrap();
    assert!(list["data"]
        .as_array()
        .unwrap()
        .iter()
        .any(|x| x["id"] == id.as_str()));
    let r = http()
        .delete(format!("http://{addr}/v1/files/{id}"))
        .bearer_auth(BOB)
        .send()
        .await
        .unwrap();
    assert_eq!(r.status(), 200);

    // Caller keys keep working; uploads (not part of the library) stay callers' only.
    let ck = caller_key(&addr).await;
    let r = http()
        .get(format!("http://{addr}/v1/files"))
        .bearer_auth(&ck)
        .send()
        .await
        .unwrap();
    assert_eq!(r.status(), 200);
    let r = http()
        .post(format!("http://{addr}/v1/uploads"))
        .bearer_auth(BOB)
        .json(&json!({"filename": "x", "purpose": "user_data", "bytes": 1, "mime_type": "text/plain"}))
        .send()
        .await
        .unwrap();
    assert_eq!(r.status(), 403);
}

//! `/v1/files`: the OpenAI and Anthropic Files APIs, so a caller that
//! uploads first and then refers to a `file_id` (SDKs, Anthropic's
//! `{"type": "file"}` document source) reaches the seat with the file
//! itself. Backed by the FileRepository (memory or postgres): files
//! survive restarts with the postgres backend, and byte quotas are
//! enforced by the repository on every write. Files are owned by the
//! uploading key's agent.

use axum::extract::{Multipart, Path, State};
use axum::http::{header, StatusCode};
use axum::response::{IntoResponse, Response};
use axum::Json;
use serde_json::{json, Value};
use uuid::Uuid;

use crate::state::AuthPrincipal;
use crate::storage::AppState;

#[derive(Clone)]
pub struct StoredFile {
    pub owner: String,
    pub filename: String,
    pub mime: String,
    pub purpose: String,
    pub bytes: Vec<u8>,
    pub created_at: i64,
}

/// Purpose of a file a seat made to answer an API task (a picture, audio).
/// Only these are served without a key, at their unguessable id.
pub const OUTPUT_PURPOSE: &str = "output";

/// `output` is reserved for files the seat produces: those are served on
/// the anonymous download route, so a caller-chosen `output` purpose
/// would hand out public URLs for caller-uploaded content. Every
/// caller-facing path that takes a purpose (file upload, uploads
/// create/complete) rejects it here.
pub fn check_caller_purpose(purpose: &str) -> Result<(), String> {
    if purpose == OUTPUT_PURPOSE {
        return Err(format!(
            "purpose \"{OUTPUT_PURPOSE}\" is reserved for files the seat produces"
        ));
    }
    // Avatars are served without a key too; only POST /v1/me/avatar makes them.
    if purpose == crate::api::me::AVATAR_PURPOSE {
        return Err("purpose \"avatar\" is reserved; use POST /v1/me/avatar".to_string());
    }
    Ok(())
}

// ── Sync read cache ──
//
// Files are immutable once stored, so a process-local cache can serve the
// deep synchronous conversion paths (ChatContent::to_text, image_urls,
// the Anthropic/Responses part folding) that cannot await. The repository
// stays the source of truth: every async read or write hydrates the
// cache, and request entry points prewarm it from the body (any
// `file_id` key, any shape). A stale hit after repo-side quota eviction
// returns content that did exist — semantically harmless, and bounded by
// the cache cap below.
fn cache() -> &'static std::sync::RwLock<std::collections::HashMap<String, StoredFile>> {
    static C: std::sync::OnceLock<
        std::sync::RwLock<std::collections::HashMap<String, StoredFile>>,
    > = std::sync::OnceLock::new();
    C.get_or_init(|| std::sync::RwLock::new(std::collections::HashMap::new()))
}

fn cache_insert(id: &str, f: &StoredFile) {
    let mut c = cache().write().unwrap();
    // Bounded: a full cache keeps its newest half by creation time.
    if c.len() >= 512 {
        let mut by_age: Vec<(i64, String)> =
            c.values().map(|f| (f.created_at, String::new())).collect();
        let mut pairs: Vec<(i64, String)> =
            c.iter().map(|(id, f)| (f.created_at, id.clone())).collect();
        pairs.sort();
        by_age.append(&mut pairs);
        for (_, id) in by_age.into_iter().take(256) {
            c.remove(&id);
        }
    }
    c.insert(id.to_string(), f.clone());
}

/// A file from the process-local cache, for sync conversion paths.
/// Misses mean "not hydrated here", not "does not exist".
pub fn cached(id: &str) -> Option<StoredFile> {
    cache().read().unwrap().get(id.trim()).cloned()
}

/// The cached file as a named data URL (see [`cached`]).
pub fn cached_data_url(id: &str) -> Option<String> {
    let f = cached(id)?;
    Some(crate::openai_compat::named_data_url(
        &f.mime,
        Some(&f.filename),
        &crate::openai_compat::b64_encode(&f.bytes),
    ))
}

/// Hydrate the cache for every `file_id` a request body names, in any
/// nested position, so the sync conversion core sees current files.
pub async fn prewarm(app: &AppState, body: &Value) {
    let mut ids = Vec::new();
    let mut stack = vec![body];
    while let Some(v) = stack.pop() {
        match v {
            Value::Object(o) => {
                for (k, x) in o {
                    if k == "file_id" {
                        if let Some(id) = x.as_str() {
                            if cached(id).is_none() {
                                ids.push(id.to_string());
                            }
                        }
                    } else {
                        stack.push(x);
                    }
                }
            }
            Value::Array(a) => stack.extend(a.iter()),
            _ => {}
        }
    }
    for id in ids {
        if let Some(f) = app.file.get_file(&id).await {
            cache_insert(&id, &f);
        }
    }
}

/// Store a file, minting its id (`file-<32 hex>`).
pub async fn put(app: &AppState, f: StoredFile) -> String {
    let id = format!("file-{}", Uuid::now_v7().simple());
    app.file.put_file(&id, f.clone()).await;
    cache_insert(&id, &f);
    id
}

/// A stored file as a named data URL, when it exists (any owner: ids are
/// unguessable and only reach the seat inside the owner's own request).
pub async fn data_url(app: &AppState, id: &str) -> Option<String> {
    let f = app.file.get_file(id.trim()).await?;
    Some(crate::openai_compat::named_data_url(
        &f.mime,
        Some(&f.filename),
        &crate::openai_compat::b64_encode(&f.bytes),
    ))
}

/// A stored file, whoever owns it (ids are unguessable).
/// When exactly these bytes were produced by the seat through this server:
/// (what made it, when). `purpose == output` is the trust signal: only
/// server-side `put` callers may set it (callers cannot upload with it), so
/// every output file in the store came back from the seat, whichever key —
/// the seat's or the caller's — it was stored under.
pub async fn made_by_seat(app: &AppState, bytes: &[u8]) -> Option<(String, i64)> {
    app.file
        .find_output_by_bytes(bytes)
        .await
        .map(|(_, ts)| ("openhuman-seat".to_string(), ts))
}

pub async fn get(app: &AppState, id: &str) -> Option<StoredFile> {
    let f = app.file.get_file(id.trim()).await?;
    cache_insert(id.trim(), &f);
    Some(f)
}

/// The mime type of common media from its first bytes.
pub fn sniff_mime(b: &[u8]) -> Option<&'static str> {
    let starts = |p: &[u8]| b.starts_with(p);
    if starts(b"\x89PNG\r\n\x1a\n") {
        Some("image/png")
    } else if starts(&[0xFF, 0xD8, 0xFF]) {
        Some("image/jpeg")
    } else if starts(b"GIF8") {
        Some("image/gif")
    } else if starts(b"RIFF") && b.get(8..12) == Some(b"WEBP") {
        Some("image/webp")
    } else if starts(b"RIFF") && b.get(8..12) == Some(b"WAVE") {
        Some("audio/wav")
    } else if starts(b"ID3") || (b.len() > 1 && b[0] == 0xFF && b[1] & 0xE0 == 0xE0) {
        Some("audio/mpeg")
    } else if starts(b"fLaC") {
        Some("audio/flac")
    } else if starts(b"OggS") {
        Some("audio/ogg")
    } else if b.get(4..8) == Some(b"ftyp") {
        Some("video/mp4")
    } else if starts(&[0x1A, 0x45, 0xDF, 0xA3]) {
        Some("video/webm")
    } else if starts(b"%PDF") {
        Some("application/pdf")
    } else {
        None
    }
}

/// `GET /files/:id`: a seat-made output, without a key, so a URL in an
/// API answer (`response_format: "url"`) opens in any browser or SDK.
pub async fn public(State(app): State<AppState>, Path(id): Path<String>) -> Response {
    let id = id.split('.').next().unwrap_or("").to_string();
    match get(&app, &id).await.filter(|f| f.purpose == OUTPUT_PURPOSE) {
        Some(f) => (
            [
                (header::CONTENT_TYPE, f.mime.clone()),
                (header::CACHE_CONTROL, "private, max-age=3600".to_string()),
            ],
            f.bytes,
        )
            .into_response(),
        None => not_found(&id),
    }
}

pub fn meta(id: &str, f: &StoredFile) -> Value {
    // One object both SDK families accept: OpenAI's FileObject fields and
    // Anthropic's FileMetadata fields side by side.
    let created = chrono::DateTime::from_timestamp(f.created_at, 0)
        .map(|d| d.to_rfc3339())
        .unwrap_or_default();
    json!({
        "id": id,
        "object": "file",
        "type": "file",
        "bytes": f.bytes.len(),
        "size_bytes": f.bytes.len(),
        "created_at": f.created_at,
        "created_at_iso": created,
        "filename": f.filename,
        "mime_type": f.mime,
        "purpose": f.purpose,
        "status": "processed",
        "downloadable": true,
    })
}

fn not_found(id: &str) -> Response {
    (
        StatusCode::NOT_FOUND,
        Json(json!({"error": {"message": format!("No such file: {id}"), "type": "invalid_request_error", "code": "file_not_found"}})),
    )
        .into_response()
}

pub async fn upload(
    State(app): State<AppState>,
    principal: AuthPrincipal,
    mut mp: Multipart,
) -> Response {
    let mut file: Option<(String, String, Vec<u8>)> = None;
    let mut purpose = "user_data".to_string();
    loop {
        let field = match mp.next_field().await {
            Ok(Some(f)) => f,
            Ok(None) => break,
            Err(e) => return (
                StatusCode::BAD_REQUEST,
                Json(json!({"error": {"message": e.to_string(), "type": "invalid_request_error"}})),
            )
                .into_response(),
        };
        let name = field.name().unwrap_or("").to_string();
        if name == "purpose" {
            purpose = field.text().await.unwrap_or_default();
            continue;
        }
        if name != "file" {
            continue;
        }
        let filename = field.file_name().unwrap_or("upload").to_string();
        let mime = field
            .content_type()
            .map(|s| s.to_string())
            .filter(|m| !m.is_empty() && m != "application/octet-stream")
            .unwrap_or_else(|| crate::openai_compat::guess_mime(&filename).to_string());
        match field.bytes().await {
            Ok(b) => file = Some((filename, mime, b.to_vec())),
            Err(e) => return (
                StatusCode::BAD_REQUEST,
                Json(json!({"error": {"message": e.to_string(), "type": "invalid_request_error"}})),
            )
                .into_response(),
        }
    }
    // `output` marks seat-made files served on the anonymous download route;
    // letting a caller set it would hand out public URLs for arbitrary
    // uploaded content. Only server-side `put` callers may use it.
    if let Err(m) = check_caller_purpose(&purpose) {
        return (
            StatusCode::BAD_REQUEST,
            Json(json!({"error": {"message": m, "type": "invalid_request_error"}})),
        )
            .into_response();
    }
    let Some((filename, mime, bytes)) = file else {
        return (
            StatusCode::BAD_REQUEST,
            Json(json!({"error": {"message": "multipart field `file` is required", "type": "invalid_request_error"}})),
        )
            .into_response();
    };
    let f = StoredFile {
        owner: principal.agent.id.clone(),
        filename,
        mime,
        purpose,
        bytes,
        created_at: chrono::Utc::now().timestamp(),
    };
    let id = put(&app, f.clone()).await;
    Json(meta(&id, &f)).into_response()
}

async fn owned(app: &AppState, principal: &AuthPrincipal, id: &str) -> Option<StoredFile> {
    let f = app.file.get_file(id).await?;
    if can_read(app, id, &f, &principal.human.id, &principal.agent.id).await {
        Some(f)
    } else {
        None
    }
}

/// Whether this key (its human and agent) may read the file: it owns it,
/// or the file was posted into a conversation it can see — a room it is a
/// current member of, or a 1:1 it takes part in (the tool side of a 1:1
/// reply reads the file with its own key).
pub async fn can_read(
    app: &AppState,
    id: &str,
    f: &StoredFile,
    human_id: &str,
    agent_id: &str,
) -> bool {
    if f.owner == agent_id {
        return true;
    }
    for cid in app.file.file_shares(id).await {
        let Some(c) = app.conversation.get(&cid).await else {
            continue;
        };
        let ok = if c.conversation_type == crate::model::conversation::ConversationType::Group {
            app.room.room_member_role(&cid, human_id).await.is_some()
        } else {
            c.participants.iter().any(|p| {
                p.participant.participant_id == agent_id || p.participant.participant_id == human_id
            })
        };
        if ok {
            return true;
        }
    }
    false
}

/// `GET /rooms/:room_id/v1/files/:file_id/content`: a file posted into
/// this room, for the room's tool joiners (their room-bound key works only
/// under the room's own base URL; the auth layer already checked the key
/// is bound to THIS room).
pub async fn room_content(
    State(app): State<AppState>,
    Path((room_id, id)): Path<(String, String)>,
) -> Response {
    let room_alive = matches!(
        app.conversation.get(&room_id).await,
        Some(c) if c.conversation_type == crate::model::conversation::ConversationType::Group
    );
    if !room_alive || !app.file.file_shares(&id).await.contains(&room_id) {
        return not_found(&id);
    }
    match get(&app, &id).await {
        Some(f) => content_response(&f),
        None => not_found(&id),
    }
}

fn content_response(f: &StoredFile) -> Response {
    let name: String = f
        .filename
        .chars()
        .map(|c| if c == '"' || c.is_control() { '_' } else { c })
        .collect();
    let ascii: String = name
        .chars()
        .map(|c| if c.is_ascii() { c } else { '_' })
        .collect();
    let disposition = format!(
        "attachment; filename=\"{}\"; filename*=UTF-8''{}",
        ascii,
        url::form_urlencoded::byte_serialize(name.as_bytes())
            .collect::<String>()
            .replace('+', "%20")
    );
    (
        [
            (header::CONTENT_TYPE, f.mime.clone()),
            (header::CONTENT_DISPOSITION, disposition),
        ],
        f.bytes.clone(),
    )
        .into_response()
}

// ── Files posted into a conversation (room messages, 1:1 replies) ──

/// `816.2 KB` style size for the readable file line.
pub fn human_size(n: usize) -> String {
    const UNITS: [&str; 4] = ["B", "KB", "MB", "GB"];
    let mut v = n as f64;
    let mut u = 0;
    while v >= 1024.0 && u < UNITS.len() - 1 {
        v /= 1024.0;
        u += 1;
    }
    if u == 0 {
        format!("{} B", n)
    } else {
        format!("{:.1} {}", v, UNITS[u])
    }
}

fn seen_base() -> &'static std::sync::RwLock<Option<String>> {
    static B: std::sync::OnceLock<std::sync::RwLock<Option<String>>> = std::sync::OnceLock::new();
    B.get_or_init(|| std::sync::RwLock::new(None))
}

/// Remember how clients reach this server (from a request's headers), for
/// file links built where no request is at hand (a WebSocket reply).
pub fn remember_base(headers: &axum::http::HeaderMap) {
    if headers.get(header::HOST).is_none() {
        return;
    }
    let b = crate::api::task::base_url(headers);
    if let Ok(mut g) = seen_base().write() {
        *g = Some(b);
    }
}

/// The absolute base for file links: `SERVER_PUBLIC_URL` /
/// `OPENHUMAN_PUBLIC_URL` when configured, else the address the last
/// client request came in on, else "" (links stay relative).
pub fn link_base() -> String {
    let env = |k: &str| std::env::var(k).ok().filter(|v| !v.trim().is_empty());
    if let Some(u) = env("SERVER_PUBLIC_URL").or_else(|| env("OPENHUMAN_PUBLIC_URL")) {
        return u.trim().trim_end_matches('/').to_string();
    }
    seen_base()
        .read()
        .ok()
        .and_then(|g| g.clone())
        .unwrap_or_default()
}

/// Validate and share the files a sender attaches to a message in
/// `conversation_id`, returning one descriptor per file:
///
/// ```json
/// {"file_id","filename","mime_type","size_bytes",
///  "download_path": "/v1/files/<id>/content",
///  "caller_download_url": "<base>/rooms/<room>/v1/files/<id>/content" | "<base>/v1/files/<id>/content"}
/// ```
///
/// The sender must be able to read each file (its own upload, or one
/// already posted somewhere they can see). Err carries a readable reason.
pub async fn attach_to_conversation(
    app: &AppState,
    conversation_id: &str,
    is_room: bool,
    file_ids: &[String],
    human_id: &str,
    agent_id: &str,
) -> Result<Vec<Value>, String> {
    if file_ids.len() > 10 {
        return Err("At most 10 files per message.".to_string());
    }
    let base = link_base();
    let mut out = Vec::with_capacity(file_ids.len());
    for raw in file_ids {
        let id = raw.trim();
        let Some(f) = get(app, id).await else {
            return Err(format!("No such file: {id}"));
        };
        if !can_read(app, id, &f, human_id, agent_id).await {
            return Err(format!("No such file: {id}"));
        }
        app.file.share_file(id, conversation_id).await;
        let caller_path = if is_room {
            format!("/rooms/{}/v1/files/{}/content", conversation_id, id)
        } else {
            format!("/v1/files/{}/content", id)
        };
        out.push(json!({
            "file_id": id,
            "filename": f.filename,
            "mime_type": f.mime,
            "size_bytes": f.bytes.len(),
            "download_path": format!("/v1/files/{}/content", id),
            "caller_download_url": format!("{}{}", base, caller_path),
        }));
    }
    Ok(out)
}

/// The line the tool side reads for one attached file:
/// `[文件] 名称 (大小) 下载: <url>`.
pub fn attachment_line(a: &Value) -> String {
    format!(
        "[文件] {} ({}) 下载: {}",
        a["filename"].as_str().unwrap_or("file"),
        human_size(a["size_bytes"].as_u64().unwrap_or(0) as usize),
        a["caller_download_url"].as_str().unwrap_or(""),
    )
}

pub async fn get_meta(
    State(app): State<AppState>,
    principal: AuthPrincipal,
    Path(id): Path<String>,
) -> Response {
    match owned(&app, &principal, &id).await {
        Some(f) => Json(meta(&id, &f)).into_response(),
        None => not_found(&id),
    }
}

pub async fn content(
    State(app): State<AppState>,
    principal: AuthPrincipal,
    Path(id): Path<String>,
) -> Response {
    match owned(&app, &principal, &id).await {
        Some(f) if f.owner == principal.agent.id => {
            ([(header::CONTENT_TYPE, f.mime.clone())], f.bytes).into_response()
        }
        // Someone else's file, shared into a conversation: offer its name.
        Some(f) => content_response(&f),
        None => not_found(&id),
    }
}

pub async fn list(State(app): State<AppState>, principal: AuthPrincipal) -> Response {
    let data: Vec<Value> = app
        .file
        .list_files(&principal.agent.id)
        .await
        .iter()
        .map(|(id, f)| meta(id, f))
        .collect();
    Json(json!({"object": "list", "data": data, "has_more": false})).into_response()
}

pub async fn delete(
    State(app): State<AppState>,
    principal: AuthPrincipal,
    Path(id): Path<String>,
) -> Response {
    if !app.file.delete_file(&principal.agent.id, &id).await {
        return not_found(&id);
    }
    Json(json!({"id": id, "object": "file", "type": "file_deleted", "deleted": true}))
        .into_response()
}

//! `/v1/me`: the signed-in human's own profile.
//!
//! Identity comes from the presented key alone: these routes only ever
//! read or change the human that key is bound to, never anyone named in
//! the request. They are the seat's (responder or legacy "both" keys, not
//! bound to a room): a caller key belongs to whoever is calling the human,
//! not to the human, and must not be able to rename them.
//!
//! - `GET    /v1/me`          the profile
//! - `PATCH  /v1/me`          change display_name, avatar_url, title, bio
//! - `POST   /v1/me/avatar`   upload a picture (raw image bytes, ≤ 1 MiB)
//! - `DELETE /v1/me/avatar`   back to the generated initials avatar
//! - `GET    /v1/avatars/:id` (public) the picture, at its unguessable id
//!
//! A change is pushed as `profile.updated` to the human's own devices and
//! to every room they are in, so other members redraw the name and face
//! without reloading.

use axum::body::Bytes;
use axum::extract::{Path, State};
use axum::http::{header, HeaderMap, StatusCode};
use axum::response::{IntoResponse, Response};
use axum::Json;
use serde_json::{json, Map, Value};

use crate::model::identity::{HumanIdentity, HumanProfilePatch};
use crate::state::AuthPrincipal;
use crate::storage::AppState;

/// Purpose of avatar files in the file store. Served publicly (by id).
pub const AVATAR_PURPOSE: &str = "avatar";
/// Where an uploaded avatar is served; stored in `avatar_url` as a path
/// relative to the server, so it survives a change of public hostname.
pub const AVATAR_PATH_PREFIX: &str = "/v1/avatars/";

const NAME_MAX_CHARS: usize = 40;
const TITLE_MAX_CHARS: usize = 60;
const BIO_MAX_CHARS: usize = 280;
const URL_MAX_CHARS: usize = 2048;
const AVATAR_MAX_BYTES: usize = 1024 * 1024;

fn err(status: StatusCode, code: &str, message: &str) -> Response {
    (
        status,
        Json(json!({ "error": { "code": code, "message": message, "type": "invalid_request_error" } })),
    )
        .into_response()
}

fn seat_only(principal: &AuthPrincipal) -> Option<Response> {
    if principal.api_key.scope.may_respond() && principal.api_key.room_id.is_none() {
        None
    } else {
        Some(err(
            StatusCode::FORBIDDEN,
            "wrong_key_scope",
            "Only the human's own (responder) key may read or edit their profile.",
        ))
    }
}

fn str_meta(h: &HumanIdentity, k: &str) -> Value {
    h.metadata
        .get(k)
        .and_then(|v| v.as_str())
        .map(|s| Value::String(s.to_string()))
        .unwrap_or(Value::Null)
}

/// The public shape of a profile.
pub fn profile_json(h: &HumanIdentity) -> Value {
    json!({
        "object": "profile",
        "id": h.id,
        "display_name": h.display_name,
        "avatar_url": h.avatar_url,
        "title": str_meta(h, "title"),
        "bio": str_meta(h, "bio"),
        "status": h.status,
        "updated_at": h.updated_at,
    })
}

/// `GET /v1/me`
pub async fn get_me(State(app): State<AppState>, principal: AuthPrincipal) -> Response {
    if let Some(r) = seat_only(&principal) {
        return r;
    }
    // Read fresh rather than from the principal: a device may have just
    // changed it.
    let h = app
        .identity
        .get_human(&principal.human.id)
        .await
        .unwrap_or_else(|| principal.human.clone());
    Json(profile_json(&h)).into_response()
}

/// Collapse whitespace runs and trim; drop control characters.
fn clean_line(s: &str) -> String {
    s.split_whitespace()
        .collect::<Vec<_>>()
        .join(" ")
        .chars()
        .filter(|c| !c.is_control())
        .collect()
}

fn valid_avatar_url(u: &str) -> bool {
    if u.chars().count() > URL_MAX_CHARS || u.chars().any(|c| c.is_whitespace() || c.is_control()) {
        return false;
    }
    if let Some(id) = u.strip_prefix(AVATAR_PATH_PREFIX) {
        return !id.is_empty() && id.chars().all(|c| c.is_ascii_alphanumeric() || c == '-');
    }
    u.starts_with("https://") && u.len() > "https://".len()
}

/// Turn a PATCH body into a patch, or the first validation error.
pub fn parse_patch(body: &Value) -> Result<HumanProfilePatch, (String, String)> {
    let bad = |code: &str, msg: &str| Err((code.to_string(), msg.to_string()));
    let Some(obj) = body.as_object() else {
        return bad("invalid_body", "Expected a JSON object.");
    };
    let known = ["display_name", "avatar_url", "title", "bio"];
    if let Some(k) = obj.keys().find(|k| !known.contains(&k.as_str())) {
        return Err((
            "unknown_field".into(),
            format!(
                "'{k}' cannot be changed here (allowed: {}).",
                known.join(", ")
            ),
        ));
    }
    let mut patch = HumanProfilePatch::default();
    match obj.get("display_name") {
        None => {}
        Some(Value::String(s)) => {
            let n = clean_line(s);
            if n.is_empty() {
                return bad("display_name_required", "display_name cannot be empty.");
            }
            if n.chars().count() > NAME_MAX_CHARS {
                return Err((
                    "display_name_too_long".into(),
                    format!("display_name is at most {NAME_MAX_CHARS} characters."),
                ));
            }
            if n.contains('@') {
                // `@name` is how room members mention each other.
                return bad("display_name_invalid", "display_name cannot contain '@'.");
            }
            patch.display_name = Some(n);
        }
        Some(_) => return bad("invalid_display_name", "display_name must be a string."),
    }
    match obj.get("avatar_url") {
        None => {}
        Some(Value::Null) => patch.avatar_url = Some(None),
        Some(Value::String(s)) if s.trim().is_empty() => patch.avatar_url = Some(None),
        Some(Value::String(s)) => {
            let u = s.trim();
            if !valid_avatar_url(u) {
                return bad(
                    "invalid_avatar_url",
                    "avatar_url must be an https:// URL or a /v1/avatars/<id> path from POST /v1/me/avatar.",
                );
            }
            patch.avatar_url = Some(Some(u.to_string()));
        }
        Some(_) => return bad("invalid_avatar_url", "avatar_url must be a string or null."),
    }
    for (key, max) in [("title", TITLE_MAX_CHARS), ("bio", BIO_MAX_CHARS)] {
        match obj.get(key) {
            None => {}
            Some(Value::Null) => patch.metadata.push((key.into(), None)),
            Some(Value::String(s)) => {
                let v = if key == "bio" {
                    s.trim()
                        .chars()
                        .filter(|c| *c == '\n' || !c.is_control())
                        .collect::<String>()
                } else {
                    clean_line(s)
                };
                if v.chars().count() > max {
                    return Err((
                        format!("{key}_too_long"),
                        format!("{key} is at most {max} characters."),
                    ));
                }
                patch.metadata.push((
                    key.into(),
                    if v.is_empty() {
                        None
                    } else {
                        Some(Value::String(v))
                    },
                ));
            }
            Some(_) => {
                return Err((
                    format!("invalid_{key}"),
                    format!("{key} must be a string or null."),
                ))
            }
        }
    }
    Ok(patch)
}

/// `PATCH /v1/me`
pub async fn patch_me(
    State(app): State<AppState>,
    principal: AuthPrincipal,
    Json(body): Json<Value>,
) -> Response {
    if let Some(r) = seat_only(&principal) {
        return r;
    }
    let patch = match parse_patch(&body) {
        Ok(p) => p,
        Err((code, msg)) => return err(StatusCode::BAD_REQUEST, &code, &msg),
    };
    apply(&app, &principal.human.id, patch).await
}

async fn apply(app: &AppState, human_id: &str, patch: HumanProfilePatch) -> Response {
    let before = app.identity.get_human(human_id).await;
    let Some(h) = app.identity.update_human_profile(human_id, &patch).await else {
        return err(
            StatusCode::NOT_FOUND,
            "profile_not_found",
            "This key's human has no profile to update.",
        );
    };
    // A replaced uploaded avatar is garbage: drop the old file.
    if let Some(old) = before.and_then(|b| b.avatar_url) {
        if h.avatar_url.as_deref() != Some(old.as_str()) {
            if let Some(id) = old.strip_prefix(AVATAR_PATH_PREFIX) {
                app.file.delete_file(&avatar_owner(human_id), id).await;
            }
        }
    }
    announce(app, &h).await;
    Json(profile_json(&h)).into_response()
}

fn avatar_owner(human_id: &str) -> String {
    format!("avatar:{human_id}")
}

/// `POST /v1/me/avatar` — the body is the image itself (png, jpeg, gif or
/// webp, sniffed from its bytes). Sets `avatar_url` and returns the profile.
pub async fn upload_avatar(
    State(app): State<AppState>,
    principal: AuthPrincipal,
    headers: HeaderMap,
    body: Bytes,
) -> Response {
    if let Some(r) = seat_only(&principal) {
        return r;
    }
    if body.is_empty() {
        return err(
            StatusCode::BAD_REQUEST,
            "empty_body",
            "Send the image bytes as the body.",
        );
    }
    if body.len() > AVATAR_MAX_BYTES {
        return err(
            StatusCode::PAYLOAD_TOO_LARGE,
            "avatar_too_large",
            "An avatar is at most 1 MiB.",
        );
    }
    let _ = headers; // the type comes from the bytes, not the claim
    let mime = match crate::api::files::sniff_mime(&body) {
        Some(m @ ("image/png" | "image/jpeg" | "image/gif" | "image/webp")) => m,
        _ => {
            return err(
                StatusCode::UNSUPPORTED_MEDIA_TYPE,
                "unsupported_image",
                "An avatar must be a PNG, JPEG, GIF or WebP image.",
            )
        }
    };
    let ext = mime.trim_start_matches("image/");
    let id = crate::api::files::put(
        &app,
        crate::api::files::StoredFile {
            owner: avatar_owner(&principal.human.id),
            filename: format!("avatar.{ext}"),
            mime: mime.to_string(),
            purpose: AVATAR_PURPOSE.to_string(),
            bytes: body.to_vec(),
            created_at: chrono::Utc::now().timestamp(),
        },
    )
    .await;
    let patch = HumanProfilePatch {
        avatar_url: Some(Some(format!("{AVATAR_PATH_PREFIX}{id}"))),
        ..Default::default()
    };
    apply(&app, &principal.human.id, patch).await
}

/// `DELETE /v1/me/avatar`
pub async fn delete_avatar(State(app): State<AppState>, principal: AuthPrincipal) -> Response {
    if let Some(r) = seat_only(&principal) {
        return r;
    }
    let patch = HumanProfilePatch {
        avatar_url: Some(None),
        ..Default::default()
    };
    apply(&app, &principal.human.id, patch).await
}

/// `GET /v1/avatars/:id` — public: an `<img>` in any member's client
/// loads it without a key. Only avatar files are served here.
pub async fn public_avatar(State(app): State<AppState>, Path(id): Path<String>) -> Response {
    let id = id.split('.').next().unwrap_or("").to_string();
    match crate::api::files::get(&app, &id)
        .await
        .filter(|f| f.purpose == AVATAR_PURPOSE)
    {
        Some(f) => (
            [
                (header::CONTENT_TYPE, f.mime.clone()),
                // A new picture gets a new id, so this one never changes.
                (
                    header::CACHE_CONTROL,
                    "public, max-age=31536000, immutable".to_string(),
                ),
                (header::X_CONTENT_TYPE_OPTIONS, "nosniff".to_string()),
            ],
            f.bytes,
        )
            .into_response(),
        None => err(StatusCode::NOT_FOUND, "avatar_not_found", "No such avatar."),
    }
}

/// Push `profile.updated` to the human's devices and every room they
/// are a member of.
async fn announce(app: &AppState, h: &HumanIdentity) {
    let data = profile_event_data(h);
    let own = crate::ws::protocol::profile_updated(&h.id, data.clone());
    let json = crate::ws::protocol::event_to_json(&own);
    app.connections.send_to_human(&h.id, &json).await;
    // Rooms in their personal trash are still rooms they are in.
    let mut rooms = app.conversation.list_for_human(&h.id).await;
    rooms.extend(app.conversation.list_deleted_for_human(&h.id).await);
    for c in rooms {
        if c.conversation_type == crate::model::conversation::ConversationType::Group {
            let ev = crate::ws::protocol::profile_updated(&c.id, data.clone());
            crate::rooms::broadcast_event(app, &c.id, &ev).await;
        }
    }
}

fn profile_event_data(h: &HumanIdentity) -> Value {
    let mut m = Map::new();
    m.insert("human_id".into(), Value::String(h.id.clone()));
    m.insert("participant_id".into(), Value::String(h.id.clone()));
    m.insert("display_name".into(), Value::String(h.display_name.clone()));
    m.insert(
        "avatar_url".into(),
        h.avatar_url
            .clone()
            .map(Value::String)
            .unwrap_or(Value::Null),
    );
    m.insert("title".into(), str_meta(h, "title"));
    Value::Object(m)
}

/// Current name and avatar of each human sender, for read paths that
/// render stored messages (whose sender name is a snapshot from when the
/// message was written). One lookup per distinct sender.
pub async fn live_senders(
    app: &AppState,
    ids: Vec<String>,
) -> std::collections::HashMap<String, (String, Option<String>)> {
    let mut out = std::collections::HashMap::new();
    for id in ids {
        if out.contains_key(&id) {
            continue;
        }
        if let Some(h) = app.identity.get_human(&id).await {
            out.insert(id, (h.display_name, h.avatar_url));
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn patch_validation() {
        assert!(
            parse_patch(&json!({"display_name": "  小明  "}))
                .unwrap()
                .display_name
                .as_deref()
                == Some("小明")
        );
        assert_eq!(
            parse_patch(&json!({"display_name": "   "})).unwrap_err().0,
            "display_name_required"
        );
        assert_eq!(
            parse_patch(&json!({"display_name": "x".repeat(41)}))
                .unwrap_err()
                .0,
            "display_name_too_long"
        );
        assert_eq!(
            parse_patch(&json!({"display_name": "a@b"})).unwrap_err().0,
            "display_name_invalid"
        );
        assert_eq!(
            parse_patch(&json!({"id": "hum_other"})).unwrap_err().0,
            "unknown_field"
        );
        assert_eq!(
            parse_patch(&json!({"avatar_url": "http://x"}))
                .unwrap_err()
                .0,
            "invalid_avatar_url"
        );
        assert_eq!(
            parse_patch(&json!({"avatar_url": "javascript:alert(1)"}))
                .unwrap_err()
                .0,
            "invalid_avatar_url"
        );
        assert!(parse_patch(&json!({"avatar_url": "/v1/avatars/file-abc123"})).is_ok());
        assert_eq!(
            parse_patch(&json!({"avatar_url": null}))
                .unwrap()
                .avatar_url,
            Some(None)
        );
        assert_eq!(
            parse_patch(&json!({"title": "t".repeat(61)}))
                .unwrap_err()
                .0,
            "title_too_long"
        );
    }

    #[test]
    fn default_names() {
        use crate::model::identity::default_display_name;
        assert_eq!(default_display_name("hum_8f3a2c"), "用户3a2c");
        assert_eq!(default_display_name("hum_"), "用户");
    }
}

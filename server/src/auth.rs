//! Authentication middleware — Bearer API Key → AuthPrincipal.
//!
//! Flow:
//!   Authorization: Bearer <api_key>
//!     → validate key via IdentityRepository
//!     → resolve AgentIdentity + bound HumanIdentity
//!     → inject AuthPrincipal into request extension

use axum::extract::Request;
use axum::http::StatusCode;
use axum::middleware::Next;
use axum::response::{IntoResponse, Json, Response};
use serde_json::json;

use crate::model::conversation::ConversationType;
use crate::model::identity::KeyScope;
use crate::storage::AppState;

// User-visible refusal texts (Chinese first, English after). Every one is
// returned at once by the middleware: no auth failure ever reaches a
// handler that could wait on a person's reply.
pub const MSG_MISSING_KEY: &str =
    "缺少 API Key，请在请求头里带上 Authorization: Bearer <key>。Missing or invalid Authorization header. Expected: Bearer <key>";
pub const MSG_INVALID_KEY: &str =
    "密钥无效，请检查 API Key。The provided API key is not recognized.";
pub const MSG_KEY_REVOKED: &str =
    "这个密钥已失效（你可能已被移出群聊，或密钥被撤销）。This key was revoked.";
pub const MSG_CALLER_REMOVED: &str =
    "你已被移出这个群聊，密钥已失效。You were removed from this room.";
pub const MSG_ROOM_NOT_FOUND: &str = "这个群聊不存在或已解散。No such room.";
pub const MSG_ROOM_SCOPE: &str =
    "这个密钥不能用于群聊入口，请使用群主发给你的群聊密钥。Room ingress needs a caller-scoped key.";
pub const MSG_NOT_BOUND: &str = "这个密钥不属于这个群聊。This key is not bound to this room.";

/// Re-export so handlers can use `crate::auth::AuthPrincipal`.
pub use crate::state::AuthPrincipal;

/// Auth middleware — checks `Authorization: Bearer <key>`.
///
/// Called via `from_fn_with_state(state, require_api_key)`.
pub async fn require_api_key(
    state: axum::extract::State<AppState>,
    mut request: Request,
    next: Next,
) -> Response {
    let auth_header = request
        .headers()
        .get("authorization")
        .and_then(|v| v.to_str().ok());

    // Anthropic clients (Claude Code with ANTHROPIC_API_KEY) send the key
    // as `x-api-key` instead of a bearer token.
    let x_api_key = request
        .headers()
        .get("x-api-key")
        .and_then(|v| v.to_str().ok())
        .map(|v| v.trim().to_string())
        .filter(|v| !v.is_empty());
    let bearer = auth_header
        .filter(|h| h.starts_with("Bearer "))
        .map(|h| h[7..].trim().to_string());
    let raw_key_owned = bearer.or(x_api_key);
    // Anthropic-shaped errors on the Messages line (`/v1/messages`, room
    // or plain), OpenAI-shaped everywhere else.
    let anthropic = is_anthropic_path(request.uri().path());
    let auth_error = |status: StatusCode, code: &str, message: &str| {
        auth_error_shaped(anthropic, status, code, message)
    };
    let raw_key = match raw_key_owned.as_deref() {
        Some(k) => k,
        _ => return auth_error(StatusCode::UNAUTHORIZED, "missing_api_key", MSG_MISSING_KEY),
    };

    let principal = state.identity.resolve_principal(raw_key).await;

    let principal = match principal {
        Some(p) => p,
        None => return auth_error(StatusCode::UNAUTHORIZED, "invalid_api_key", MSG_INVALID_KEY),
    };

    // A revoked key authenticates nothing, on any route. Say so plainly
    // (it used to fall through to a misleading wrong_key_scope). A room
    // caller key revoked while its room still exists means the owner
    // removed that person.
    if principal.api_key.scope == KeyScope::Revoked {
        if let Some(rid) = principal.api_key.room_id.as_deref() {
            let room_alive = matches!(
                state.conversation.get(rid).await,
                Some(c) if c.conversation_type == ConversationType::Group
            );
            if room_alive {
                return auth_error(StatusCode::FORBIDDEN, "caller_removed", MSG_CALLER_REMOVED);
            }
        }
        return auth_error(StatusCode::FORBIDDEN, "key_revoked", MSG_KEY_REVOKED);
    }

    // Which side this route belongs to. The OpenAI-compatible ingress is
    // the caller's; everything else under the protected router (history,
    // trash, renames, the agent seat) is the responder's.
    let raw_path = request.uri().path();
    let path = raw_path
        .strip_prefix("/v1")
        .filter(|p| p.starts_with("/v1/"))
        .unwrap_or(raw_path);
    let caller_route = path == "/v1/chat/completions"
        || path == "/v1/models"
        || path.starts_with("/v1/models/")
        || path == "/v1/tokenizers"
        || path == "/v1/responses"
        || path.starts_with("/v1/messages")
        || path == "/v1/files"
        || path.starts_with("/v1/files/")
        || path == "/v1/uploads"
        || path.starts_with("/v1/uploads/")
        || path == "/v1/batches"
        || path.starts_with("/v1/batches/")
        || path == "/v1/vector_stores"
        || path.starts_with("/v1/vector_stores/")
        || path == "/v1/agents"
        || path.starts_with("/v1/agents/")
        || path == "/v1/videos"
        || path.starts_with("/v1/videos/")
        || path == "/v1/webhook_endpoints"
        || path.starts_with("/v1/webhook_endpoints/")
        || path == "/v1/webhook_event_types"
        || path == "/v1/chatkit"
        || path.starts_with("/v1/chatkit/")
        || path == "/v1/evals"
        || path.starts_with("/v1/evals/")
        || path.starts_with("/v1/fine_tuning/alpha/graders/")
        || path == "/v1/moderations"
        || path == "/v1/decisions"
        || path == "/v1/assistants"
        || path.starts_with("/v1/assistants/")
        || path == "/v1/threads"
        || path.starts_with("/v1/threads/")
        || path.starts_with("/v1/replies");
    // Room ingress: `/rooms/<id>/v1/...` (including the `/v1/v1` alias).
    // Only the caller key bound to THIS room passes — an unbound key is
    // refused, and so is a key bound to a different room.
    let room_prefix = raw_path
        .strip_prefix("/rooms/")
        .and_then(|rest| rest.split('/').next())
        .filter(|rid| {
            raw_path
                .strip_prefix(&format!("/rooms/{}/", rid))
                .map(|tail| tail.starts_with("v1/") || tail == "v1")
                .unwrap_or(false)
        })
        .map(|rid| rid.to_string());

    if let Some(rid) = room_prefix.as_deref() {
        if !principal.api_key.scope.may_call() {
            return auth_error(StatusCode::FORBIDDEN, "wrong_key_scope", MSG_ROOM_SCOPE);
        }
        if principal.api_key.room_id.as_deref() != Some(rid) {
            return auth_error(
                StatusCode::FORBIDDEN,
                "key_not_bound_to_room",
                MSG_NOT_BOUND,
            );
        }
    } else if caller_route && principal.api_key.room_id.is_some() {
        // A room-bound key never works on the plain 1:1 ingress.
        return auth_error(
            StatusCode::FORBIDDEN,
            "room_key_on_plain_ingress",
            "This key is bound to a room; use its /rooms/<id>/v1 base URL.",
        );
    }

    // The human's own file library (list, meta, content, upload, delete)
    // is the seat's as much as the caller's: files are owned by the key's
    // agent either way. Only these routes; /v1/uploads etc. stay callers'.
    let file_library_route = path == "/v1/files" || path.starts_with("/v1/files/");
    let allowed = if file_library_route && room_prefix.is_none() {
        principal.api_key.scope.may_call() || principal.api_key.scope.may_respond()
    } else if room_prefix.is_some() || caller_route {
        principal.api_key.scope.may_call()
    } else {
        principal.api_key.scope.may_respond()
    };
    if !allowed {
        return auth_error(
            StatusCode::FORBIDDEN,
            "wrong_key_scope",
            &format!(
                "This key's scope is '{}' and cannot be used on {}.",
                principal.api_key.scope.as_str(),
                path
            ),
        );
    }

    request.extensions_mut().insert(principal);
    next.run(request).await
}

/// The Anthropic Messages line: `/v1/messages...`, `/v1/v1/messages...`,
/// and the room forms `/rooms/<id>/v1/messages` (+ `/v1/v1`).
fn is_anthropic_path(raw_path: &str) -> bool {
    let tail = match raw_path.strip_prefix("/rooms/") {
        Some(rest) => match rest.find('/') {
            Some(i) => &rest[i..],
            None => return false,
        },
        None => raw_path,
    };
    let tail = tail.strip_prefix("/v1").unwrap_or(tail);
    let tail = tail.strip_prefix("/v1").unwrap_or(tail);
    tail == "/messages" || tail.starts_with("/messages/")
}

/// An auth refusal, answered immediately and with the connection closed
/// (a refused client should reconnect fresh, not reuse a socket).
/// OpenAI shape `{"error":{"code","message","type"}}`; on the Messages
/// line the Anthropic shape `{"type":"error","error":{"type","message"}}`
/// (plus the same `code`, which Anthropic clients ignore).
fn auth_error_shaped(anthropic: bool, status: StatusCode, code: &str, message: &str) -> Response {
    let body = if anthropic {
        let kind = match status {
            StatusCode::UNAUTHORIZED => "authentication_error",
            StatusCode::FORBIDDEN => "permission_error",
            StatusCode::NOT_FOUND => "not_found_error",
            _ => "invalid_request_error",
        };
        json!({"type": "error", "error": {"type": kind, "message": message, "code": code}})
    } else {
        json!({
            "error": {
                "message": message,
                "type": "invalid_request_error",
                "code": code
            }
        })
    };
    let mut resp = (status, Json(body)).into_response();
    resp.headers_mut().insert(
        axum::http::header::CONNECTION,
        axum::http::HeaderValue::from_static("close"),
    );
    resp
}

/// Axum extractor — pulls `AuthPrincipal` from request extensions.
#[axum::async_trait]
impl<S> axum::extract::FromRequestParts<S> for AuthPrincipal
where
    S: Send + Sync,
{
    type Rejection = (StatusCode, Json<serde_json::Value>);

    async fn from_request_parts(
        parts: &mut axum::http::request::Parts,
        _state: &S,
    ) -> Result<Self, Self::Rejection> {
        parts.extensions.get::<AuthPrincipal>().cloned().ok_or((
            StatusCode::UNAUTHORIZED,
            Json(json!({
                "error": {
                    "message": "Authentication required.",
                    "type": "invalid_request_error",
                    "code": "no_principal"
                }
            })),
        ))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn messages_line_is_recognised() {
        assert!(is_anthropic_path("/v1/messages"));
        assert!(is_anthropic_path("/v1/v1/messages"));
        assert!(is_anthropic_path("/v1/messages/count_tokens"));
        assert!(is_anthropic_path("/rooms/r1/v1/messages"));
        assert!(is_anthropic_path("/rooms/r1/v1/v1/messages"));
        assert!(!is_anthropic_path("/rooms/r1/v1/chat/completions"));
        assert!(!is_anthropic_path("/v1/rooms/r1/messages"));
        assert!(!is_anthropic_path("/v1/responses"));
    }
}

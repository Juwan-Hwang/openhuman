//! Local, deterministic answers to a caller tool's auxiliary requests.
//!
//! Caller tools send side calls around the real chat: Claude Code asks for a
//! session title with every first message, Codex asks for a thread title,
//! other clients ask for input-box suggestions or a summary. None of these
//! were typed by the person writing, so none of them may reach the person
//! answering: delivered, each one opened a second, phantom conversation on
//! Alice's screen (and the client opened it first, so her reply went to the
//! title call while the real question waited).
//!
//! There is no AI in OpenHuman, and these answers are no exception. Each one
//! is a pure function of the request: a title is the first words of what the
//! person typed, a suggestion list is empty, a JSON schema is filled with the
//! simplest value that validates. Nothing here pretends to be the human.

use axum::{
    response::{
        sse::{Event as SseEvent, Sse},
        IntoResponse, Response,
    },
    Json,
};
use serde_json::{json, Map, Value};
use uuid::Uuid;

use crate::openai_compat::{
    ChatCompletionChunk, ChatCompletionRequest, ChatCompletionResponse, ChatRole,
};

/// What an auxiliary request gets back.
#[derive(Debug, Clone, PartialEq)]
pub(crate) enum AuxAnswer {
    /// Plain assistant text (a title, JSON text, `NO_SUGGESTION`...).
    Text(String),
    /// A call to the request's one forced tool (Grok's `session_title`).
    Tool { name: String, arguments: Value },
}

/// Words a title keeps at most (Claude Code asks for two to five).
const TITLE_WORDS: usize = 5;
/// Characters a title keeps at most when the text has no spaces (CJK).
const TITLE_CHARS_CJK: usize = 16;
/// Characters a title keeps at most in any language.
const TITLE_CHARS_MAX: usize = 48;
const FALLBACK_TITLE: &str = "New conversation";

/// The text the person actually typed, as the side call quotes it.
fn source_text(req: &ChatCompletionRequest) -> String {
    let users: Vec<String> = req
        .messages
        .iter()
        .filter(|m| m.role == ChatRole::User)
        .map(|m| m.content.to_text())
        .collect();
    // Claude Code (and WorkBuddy) wrap the transcript in <session> tags.
    for u in users.iter().rev() {
        if let (Some(s), Some(e)) = (u.find("<session>"), u.rfind("</session>")) {
            if e > s {
                let inner = u[s + "<session>".len()..e].trim();
                if !inner.is_empty() {
                    return inner.to_string();
                }
            }
        }
    }
    let last = users.last().cloned().unwrap_or_default();
    // Codex: "Generate a concise, single-line task title ... " followed by
    // the user's prompt as the last paragraph.
    if last
        .trim_start()
        .starts_with("Generate a concise, single-line task title")
    {
        if let Some(p) = last
            .split("\n\n")
            .map(str::trim)
            .filter(|p| !p.is_empty())
            .last()
        {
            if !p.starts_with("Generate a concise") {
                // Codex 0.17x labels the prompt: "User prompt:\n<text>".
                let p = p.strip_prefix("User prompt:").unwrap_or(p).trim();
                return p.to_string();
            }
        }
    }
    last
}

/// A short title made of the first words of `text`. Deterministic, and
/// recognisably mechanical: it is a prefix of what was typed, nothing more.
pub(crate) fn title_from(text: &str) -> String {
    // Skip a leading user-quote line marker and collapse whitespace.
    let flat: String = text.split_whitespace().collect::<Vec<_>>().join(" ");
    let words: Vec<&str> = flat.split(' ').filter(|w| !w.is_empty()).collect();
    let mut t = if words.len() > 1 {
        words
            .iter()
            .take(TITLE_WORDS)
            .copied()
            .collect::<Vec<_>>()
            .join(" ")
    } else {
        flat.chars().take(TITLE_CHARS_CJK).collect()
    };
    // A CJK sentence with a stray space still has long "words".
    let cjk = t.chars().any(|c| ('\u{3040}'..='\u{9fff}').contains(&c));
    let cap = if cjk {
        TITLE_CHARS_CJK
    } else {
        TITLE_CHARS_MAX
    };
    if t.chars().count() > cap {
        t = t.chars().take(cap).collect();
    }
    let t = t
        .trim_end_matches(|c: char| c.is_whitespace() || ",.;:!?，。；：！？、…—-".contains(c))
        .trim()
        .to_string();
    if t.is_empty() {
        FALLBACK_TITLE.to_string()
    } else {
        t
    }
}

/// `s` cut to at most `max` characters, on a word boundary when it has one.
fn cap_chars(s: &str, max: usize) -> String {
    if s.chars().count() <= max {
        return s.to_string();
    }
    let cut: String = s.chars().take(max).collect();
    match cut.rfind(' ') {
        Some(i) if i > 0 => cut[..i].trim_end().to_string(),
        _ => cut,
    }
}

/// The simplest value that validates against `schema`, with every string
/// set to `title` (titles are what these schemas ask for).
fn fill_schema(schema: &Value, title: &str, depth: usize) -> Value {
    if depth > 8 {
        return Value::Null;
    }
    if let Some(c) = schema.get("const") {
        return c.clone();
    }
    if let Some(e) = schema.get("enum").and_then(|e| e.as_array()) {
        if let Some(first) = e.first() {
            return first.clone();
        }
    }
    let ty = match schema.get("type") {
        Some(Value::String(s)) => s.as_str(),
        Some(Value::Array(a)) => a
            .iter()
            .filter_map(|v| v.as_str())
            .find(|s| *s != "null")
            .unwrap_or("null"),
        _ if schema.get("properties").is_some() => "object",
        _ => "string",
    };
    match ty {
        "object" => {
            let mut out = Map::new();
            if let Some(props) = schema.get("properties").and_then(|p| p.as_object()) {
                for (k, v) in props {
                    out.insert(k.clone(), fill_schema(v, title, depth + 1));
                }
            }
            Value::Object(out)
        }
        "array" => {
            let min = schema.get("minItems").and_then(|v| v.as_u64()).unwrap_or(0);
            let item = schema.get("items").cloned().unwrap_or(json!({}));
            Value::Array(
                (0..min.min(8))
                    .map(|_| fill_schema(&item, title, depth + 1))
                    .collect(),
            )
        }
        "boolean" => Value::Bool(false),
        "integer" | "number" => json!(schema.get("minimum").cloned().unwrap_or(json!(0))),
        "null" => Value::Null,
        _ => Value::String(title.to_string()),
    }
}

/// The forced tool of a side call, if it has exactly one.
fn forced_tool(req: &ChatCompletionRequest) -> Option<(String, Vec<String>)> {
    super::openai::forced_tool(req)
}

/// The side calls the server answers by itself.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum LocalKind {
    /// A session or thread title (Claude Code, Codex, Grok, opencode...).
    Title,
    /// An input-box suggestion list (`NO_SUGGESTION` / `{"suggestions": []}`).
    Suggestions,
    /// Claude Code's WebFetch: a page handed back with a question about it.
    WebFetch,
}

/// The property names of the object a JSON schema asks for.
fn schema_properties(rf: &Value) -> Vec<String> {
    rf.pointer("/json_schema/schema/properties")
        .or_else(|| rf.pointer("/schema/properties"))
        .and_then(|p| p.as_object())
        .map(|o| o.keys().map(|k| k.to_lowercase()).collect())
        .unwrap_or_default()
}

/// Which side call `req` is, when it is one the server can answer itself
/// without a person: a title, a suggestion list or a WebFetch page.
///
/// `is_auxiliary_request` is deliberately broad: it keeps side calls out of
/// the main chat's conversation. Answering is narrower. A side call this
/// does not recognise (a summary, a commit message, a one-shot request for
/// JSON...) may be exactly what a caller wants a person to write, so it is
/// still delivered, as its own auxiliary conversation, and never answered
/// with a made-up value.
pub(crate) fn local_kind(req: &ChatCompletionRequest) -> Option<LocalKind> {
    let users: Vec<String> = req
        .messages
        .iter()
        .filter(|m| m.role == ChatRole::User)
        .map(|m| m.content.to_text())
        .collect();
    if users
        .last()
        .is_some_and(|u| u.trim_start().starts_with("Web page content:"))
    {
        return Some(LocalKind::WebFetch);
    }
    if let Some((name, _)) = forced_tool(req) {
        return name
            .to_lowercase()
            .contains("title")
            .then_some(LocalKind::Title);
    }
    if users.iter().any(|u| {
        u.trim_start()
            .starts_with("Generate a concise, single-line task title")
    }) {
        return Some(LocalKind::Title);
    }
    let rf_type = req
        .response_format
        .as_ref()
        .and_then(|rf| rf.get("type"))
        .and_then(|t| t.as_str());
    if rf_type == Some("json_schema") {
        let props = schema_properties(req.response_format.as_ref().unwrap());
        if props.iter().any(|p| p == "suggestions") {
            return Some(LocalKind::Suggestions);
        }
        if props.iter().any(|p| p == "title") {
            return Some(LocalKind::Title);
        }
        // Some other contract: a person answers it.
        return None;
    }
    let sp: String = req
        .messages
        .iter()
        .filter(|m| m.role == ChatRole::System)
        .map(|m| m.content.to_text())
        .collect::<Vec<_>>()
        .join("\n");
    let head: String = sp.chars().take(400).collect::<String>().to_lowercase();
    if head.contains("no_suggestion") || head.contains("\"suggestions\"") {
        return Some(LocalKind::Suggestions);
    }
    if head.contains("title") || head.contains("标题") {
        return Some(LocalKind::Title);
    }
    None
}

/// The deterministic answer to an auxiliary request.
pub(crate) fn answer(req: &ChatCompletionRequest) -> AuxAnswer {
    let source = source_text(req);
    let title = title_from(&source);

    if let Some((name, required)) = forced_tool(req) {
        let mut args = Map::new();
        for p in required {
            args.insert(p, Value::String(title.clone()));
        }
        return AuxAnswer::Tool {
            name,
            arguments: Value::Object(args),
        };
    }

    if let Some(rf) = &req.response_format {
        match rf.get("type").and_then(|v| v.as_str()) {
            Some("json_schema") => {
                let schema = rf
                    .pointer("/json_schema/schema")
                    .or_else(|| rf.get("schema"))
                    .cloned()
                    .unwrap_or(
                        json!({"type": "object", "properties": {"title": {"type": "string"}}}),
                    );
                let cap = schema
                    .pointer("/properties/title/maxLength")
                    .and_then(|v| v.as_u64())
                    .unwrap_or(u64::MAX) as usize;
                let title = cap_chars(&title, cap);
                return AuxAnswer::Text(fill_schema(&schema, &title, 0).to_string());
            }
            Some("json_object") => {
                return AuxAnswer::Text(json!({ "title": title }).to_string());
            }
            _ => {}
        }
    }

    let sp: String = req
        .messages
        .iter()
        .filter(|m| m.role == ChatRole::System)
        .map(|m| m.content.to_text())
        .collect::<Vec<_>>()
        .join("\n");
    let last_user = req
        .messages
        .iter()
        .rev()
        .find(|m| m.role == ChatRole::User)
        .map(|m| m.content.to_text())
        .unwrap_or_default();

    // Claude Code's WebFetch: the page itself is the only honest answer a
    // program without a model can give.
    if let Some(rest) = last_user.trim_start().strip_prefix("Web page content:") {
        let page: String = rest.trim().chars().take(4000).collect();
        return AuxAnswer::Text(page);
    }

    let hay = format!("{}\n{}", sp, last_user).to_lowercase();
    if hay.contains("no_suggestion") {
        return AuxAnswer::Text("NO_SUGGESTION".to_string());
    }
    if hay.contains("\"suggestions\"") {
        return AuxAnswer::Text(json!({ "suggestions": [] }).to_string());
    }
    if hay.contains("\"title\"") || hay.contains("{title") {
        return AuxAnswer::Text(json!({ "title": title }).to_string());
    }
    AuxAnswer::Text(title)
}

/// Answer an auxiliary request on the spot, streaming or not, in the shape
/// the caller asked for. Nothing is stored and nothing reaches the human.
pub(crate) fn respond(req: ChatCompletionRequest) -> Response {
    let model_name = req.model.clone().unwrap_or_else(|| "openhuman".to_string());
    let ans = answer(&req);
    // The answer is made of the person's own words: log its shape, not it.
    let chars = match &ans {
        AuxAnswer::Text(t) => t.chars().count(),
        AuxAnswer::Tool { arguments, .. } => arguments.to_string().chars().count(),
    };
    tracing::info!(
        kind = ?local_kind(&req),
        tool = matches!(ans, AuxAnswer::Tool { .. }),
        chars,
        "Auxiliary request answered locally (not delivered to the human)"
    );
    if !req.stream {
        return match ans {
            AuxAnswer::Text(t) => Json(ChatCompletionResponse::from_human_reply(&t, &model_name)),
            AuxAnswer::Tool { name, arguments } => Json(ChatCompletionResponse::from_tool_call(
                &name,
                &arguments,
                &model_name,
            )),
        }
        .into_response();
    }
    let completion_id = format!("chatcmpl-{}", Uuid::now_v7().simple());
    let stream = async_stream::stream! {
        let role = ChatCompletionChunk::role_header(&completion_id, &model_name);
        yield Ok::<SseEvent, std::convert::Infallible>(
            SseEvent::default().data(serde_json::to_string(&role).unwrap()),
        );
        match &ans {
            AuxAnswer::Text(t) => {
                let chunk = ChatCompletionChunk::content_delta(&completion_id, t, &model_name);
                yield Ok(SseEvent::default().data(serde_json::to_string(&chunk).unwrap()));
                let fin = ChatCompletionChunk::finish(&completion_id, &model_name);
                yield Ok(SseEvent::default().data(serde_json::to_string(&fin).unwrap()));
            }
            AuxAnswer::Tool { name, arguments } => {
                let call_id = format!("call_{}", Uuid::now_v7().simple());
                let chunk = ChatCompletionChunk::tool_call_delta(
                    &completion_id, &call_id, name, &arguments.to_string(), &model_name,
                );
                yield Ok(SseEvent::default().data(serde_json::to_string(&chunk).unwrap()));
                let fin = ChatCompletionChunk::finish_tool_calls(&completion_id, &model_name);
                yield Ok(SseEvent::default().data(serde_json::to_string(&fin).unwrap()));
            }
        }
        let usage = ChatCompletionChunk::usage_chunk(&completion_id, &model_name);
        yield Ok(SseEvent::default().data(serde_json::to_string(&usage).unwrap()));
        yield Ok(SseEvent::default().data("[DONE]"));
    };
    Sse::new(stream).into_response()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn req(v: Value) -> ChatCompletionRequest {
        serde_json::from_value(v).unwrap()
    }

    /// The shape of Claude Code 2.1.306's title request after the
    /// Anthropic → Chat translation (captured 2026-12-09 for the launch film).
    fn claude_code_title(session: &str) -> ChatCompletionRequest {
        req(json!({
            "model": "openhuman-human",
            "stream": true,
            "tools": [],
            "response_format": {"type": "json_schema", "json_schema": {"name": "out", "schema": {
                "type": "object",
                "properties": {"title": {"type": "string"}},
                "required": ["title"], "additionalProperties": false}}},
            "messages": [
                {"role": "system", "content": "You are naming a coding session so the user can pick it out of a long list of sessions."},
                {"role": "user", "content": format!("<session>\n{session}\n</session>\n\nWrite the title in the predominant language of the session.")}
            ]
        }))
    }

    #[test]
    fn claude_code_title_is_first_words_as_json() {
        let r = claude_code_title("Alice, got 10 minutes to look at the API design before 5?");
        assert!(super::super::openai::is_auxiliary_request(&r));
        assert_eq!(
            answer(&r),
            AuxAnswer::Text(r#"{"title":"Alice, got 10 minutes to"}"#.to_string())
        );
    }

    #[test]
    fn chinese_title_is_a_prefix_without_trailing_punctuation() {
        let r = claude_code_title("Alice，五点前能帮我看一下接口设计吗？大概十分钟");
        let AuxAnswer::Text(t) = answer(&r) else {
            panic!()
        };
        let v: Value = serde_json::from_str(&t).unwrap();
        let title = v["title"].as_str().unwrap();
        assert!("Alice，五点前能帮我看一下接口设计吗？大概十分钟".starts_with(title));
        assert!(title.chars().count() <= TITLE_CHARS_CJK);
        assert!(!title.ends_with('，'));
    }

    #[test]
    fn answers_are_deterministic() {
        let r = claude_code_title("hello there, a fixed sentence");
        assert_eq!(answer(&r), answer(&r));
    }

    #[test]
    fn codex_title_uses_the_prompt_paragraph() {
        let r = req(json!({"model": "m", "messages": [{"role": "user",
            "content": "Generate a concise, single-line task title for this request.\n\nUser prompt:\nIs the staging deploy still waiting on your review?"}]}));
        assert_eq!(
            answer(&r),
            AuxAnswer::Text("Is the staging deploy still".into())
        );
    }

    #[test]
    fn suggestions_are_empty_and_forced_tools_are_called() {
        let s = req(json!({"model": "m", "messages": [
            {"role": "system", "content": "Suggest the next prompt. Reply NO_SUGGESTION when none."},
            {"role": "user", "content": "x"}]}));
        assert_eq!(answer(&s), AuxAnswer::Text("NO_SUGGESTION".into()));
        let t = req(json!({"model": "m",
            "tools": [{"type": "function", "function": {"name": "session_title",
                "parameters": {"type": "object", "properties": {"session_title": {"type": "string"}}, "required": ["session_title"]}}}],
            "tool_choice": "required",
            "messages": [{"role": "system", "content": "Write a title"}, {"role": "user", "content": "deploy the docs site"}]}));
        assert_eq!(
            answer(&t),
            AuxAnswer::Tool {
                name: "session_title".into(),
                arguments: json!({"session_title": "deploy the docs site"})
            }
        );
    }

    #[test]
    fn schema_fill_validates_simple_shapes() {
        let s = json!({"type": "object", "properties": {
            "title": {"type": "string"}, "isNew": {"type": "boolean"},
            "tags": {"type": "array", "items": {"type": "string"}},
            "mode": {"enum": ["a", "b"]}}});
        assert_eq!(
            fill_schema(&s, "T", 0),
            json!({"title": "T", "isNew": false, "tags": [], "mode": "a"})
        );
    }

    #[test]
    fn only_recognised_side_calls_are_answered_locally() {
        use super::super::openai::is_auxiliary_request;
        // Titles, suggestions, WebFetch: answered here.
        assert_eq!(
            local_kind(&claude_code_title("deploy the docs")),
            Some(LocalKind::Title)
        );
        let codex = req(json!({"model": "m", "messages": [{"role": "user",
            "content": "Generate a concise, single-line task title for this request.\n\nhi"}]}));
        assert_eq!(local_kind(&codex), Some(LocalKind::Title));
        let sugg = req(json!({"model": "m", "messages": [
            {"role": "system", "content": "Suggest the next prompt. Reply NO_SUGGESTION when none."},
            {"role": "user", "content": "x"}]}));
        assert_eq!(local_kind(&sugg), Some(LocalKind::Suggestions));
        let page = req(json!({"model": "m", "messages": [
            {"role": "user", "content": "Web page content:\n<html>hi</html>\n\nWhat does it say?"}]}));
        assert_eq!(local_kind(&page), Some(LocalKind::WebFetch));

        // Side calls a person may well be meant to answer: still auxiliary
        // (kept out of the main chat), but never answered with made-up text.
        let summary = req(json!({"model": "m", "messages": [
            {"role": "system", "content": "Summarize the deploy log for the on-call channel."},
            {"role": "user", "content": "12:01 build ok\n12:04 canary 2% errors"}]}));
        assert!(is_auxiliary_request(&summary));
        assert_eq!(local_kind(&summary), None);
        let commit = req(json!({"model": "m", "messages": [
            {"role": "system", "content": "Write a commit message for this diff."},
            {"role": "user", "content": "+fn a() {}"}]}));
        assert!(is_auxiliary_request(&commit));
        assert_eq!(local_kind(&commit), None);
        let verdict = req(json!({"model": "m",
            "response_format": {"type": "json_schema", "json_schema": {"name": "review", "schema": {
                "type": "object", "properties": {"approve": {"type": "boolean"}, "reason": {"type": "string"}}}}},
            "messages": [{"role": "user", "content": "Can this ship today?"}]}));
        assert!(is_auxiliary_request(&verdict));
        assert_eq!(local_kind(&verdict), None);
        let json_obj = req(
            json!({"model": "m", "response_format": {"type": "json_object"},
            "messages": [{"role": "user", "content": "Rate the mockup 1-5 as JSON."}]}),
        );
        assert!(is_auxiliary_request(&json_obj));
        assert_eq!(local_kind(&json_obj), None);
        let forced = req(json!({"model": "m",
            "tools": [{"type": "function", "function": {"name": "approve_deploy",
                "parameters": {"type": "object", "properties": {"ok": {"type": "boolean"}}, "required": ["ok"]}}}],
            "tool_choice": "required",
            "messages": [{"role": "user", "content": "ship it?"}]}));
        assert_eq!(local_kind(&forced), None);
    }

    #[test]
    fn empty_text_falls_back() {
        assert_eq!(title_from("   "), FALLBACK_TITLE);
    }
}

//! Repository trait definitions — the storage abstraction layer.
//!
//! These traits define the contract between the service layer and the
//! storage layer. The current implementation is `MemoryStore`, but the
//! same traits will be implemented by a SQLx-backed PostgreSQL store
//! in a future phase.
//!
//! Design principles:
//! - All methods are `async` (use `#[async_trait]`)
//! - Methods take `&self` or `&mut self` — the concrete store manages
//!   interior mutability (e.g., `Mutex<Store>` or `PgPool`)
//! - All return `Option` or `Result` — no panics
//! - Types from `crate::model` are used directly — no storage-specific types

use async_trait::async_trait;
use tokio::sync::mpsc;

use crate::model::agent_capability::AgentCapability;
use crate::model::agent_context::AgentContext;
use crate::model::conversation::Conversation;
use crate::model::identity::{AgentIdentity, ApiKey, HumanIdentity};
use crate::model::message::Message;
use crate::state::AuthPrincipal;

// ── Identity Repository ──

/// Identity storage — humans, agents, and API key resolution.
#[async_trait]
pub trait IdentityRepository: Send + Sync {
    /// Resolve an API key string into the full principal
    /// (agent + human + key record).
    async fn resolve_principal(&self, raw_key: &str) -> Option<AuthPrincipal>;

    /// Insert a human identity.
    async fn insert_human(&self, human: HumanIdentity);

    /// Insert an agent identity.
    async fn insert_agent(&self, agent: AgentIdentity);

    /// Insert an API key.
    async fn insert_api_key(&self, key: ApiKey);

    /// The current scope of a key, by its id; `None` when no such key
    /// exists. Credentials derived from a key (a ChatKit client secret)
    /// check this on every use, so revoking or deleting the key cuts them
    /// off at once instead of at their expiry. The default knows no key,
    /// so a backend that does not implement it fails closed.
    async fn api_key_scope(&self, id: &str) -> Option<crate::model::identity::KeyScope> {
        let _ = id;
        None
    }

    /// The 1:1 caller keys a human handed out (not bound to a room),
    /// oldest first. The default knows none.
    async fn list_caller_keys(&self, human_id: &str) -> Vec<crate::model::identity::CallerKeyInfo> {
        let _ = human_id;
        Vec::new()
    }

    /// Revoke one key the human owns. `false` when the human owns no
    /// such key. The default revokes nothing (fails closed: the key keeps
    /// its scope, and the caller is told it did not happen).
    async fn revoke_key(&self, human_id: &str, key_id: &str) -> bool {
        let _ = (human_id, key_id);
        false
    }

    /// Get a human by ID.
    async fn get_human(&self, id: &str) -> Option<HumanIdentity>;

    /// Get an agent by ID.
    ///
    /// History listings want the agent's display name; without it a
    /// console can only show the raw `agt_...` id.
    async fn get_agent(&self, id: &str) -> Option<AgentIdentity> {
        let _ = id;
        None
    }

    /// Record a human's presence status.
    ///
    /// Called when the console sends `presence.update`. The status is what
    /// lets an agent (or a second device) tell "away" from "offline"
    /// without guessing from socket state.
    async fn set_human_status(
        &self,
        id: &str,
        status: crate::model::identity::HumanStatus,
    ) -> bool {
        let _ = (id, status);
        false
    }

    /// Apply a human's edit of their own profile and return the result;
    /// `None` when no such human exists. The default changes nothing
    /// (fails closed: the caller is told it did not happen).
    async fn update_human_profile(
        &self,
        id: &str,
        patch: &crate::model::identity::HumanProfilePatch,
    ) -> Option<HumanIdentity> {
        let _ = (id, patch);
        None
    }

    /// Rename an agent, restricted to agents this human actually talks to.
    ///
    /// The seeded name is rarely what the human calls the thing. Scoping
    /// the update to the caller's own agents keeps one key from renaming
    /// somebody else's.
    /// `api_key_id` is the key presenting the request.
    ///
    /// Checking only that *some* key pairs this agent with this human is
    /// not enough: two different agents' keys can belong to the same
    /// human, and either could then rename the other. The presented key
    /// has to be the one the agent is issued under.
    async fn rename_agent(
        &self,
        agent_id: &str,
        human_id: &str,
        api_key_id: &str,
        name: &str,
    ) -> Option<AgentIdentity> {
        let _ = (agent_id, human_id, api_key_id, name);
        None
    }
}

// ── Conversation Repository ──

/// Conversation storage — find, create, and query conversations.
#[async_trait]
pub trait ConversationRepository: Send + Sync {
    /// Find or create the conversation scoped to `(agent_id, human_id, session_key)`.
    ///
    /// **All three dimensions participate in the lookup.** Historically only
    /// `agent_id` (Postgres) or `(agent_id, human_id)` (memory) participated,
    /// which collapsed every chat window opened with the same API key onto a
    /// single shared transcript — see the `session_key` note below.
    ///
    /// `session_key` is derived by [`crate::api::openai::resolve_session_key`]
    /// from, in priority order: an explicit conversation id from the caller
    /// (header or request body), the OpenAI `user` field, and finally a
    /// fingerprint of the system prompt. It is never empty — the caller
    /// guarantees a non-empty value so that legacy conversations written
    /// before this dimension existed never match.
    async fn find_or_create(
        &self,
        agent_id: &str,
        human_id: &str,
        session_key: &str,
        system_prompt: Option<String>,
    ) -> Conversation;

    /// Get a conversation by ID.
    async fn get(&self, id: &str) -> Option<Conversation>;

    /// Find a conversation by its agent participant ID.
    async fn get_by_agent(&self, agent_id: &str) -> Option<Conversation>;

    /// List all conversations where the given human is a participant.
    ///
    /// Used by the WS handler to drain pending messages across all
    /// conversations for a human (not just one hardcoded agent).
    ///
    /// Deleted conversations are excluded — see [Self::list_deleted].
    async fn list_for_human(&self, human_id: &str) -> Vec<Conversation>;

    /// Move a conversation to the trash.
    ///
    /// The row and its messages survive; only `deleted_at` is stamped. A
    /// delete that destroyed the transcript outright left no way back.
    async fn soft_delete(&self, id: &str) -> bool;

    /// Take a conversation back out of the trash.
    async fn restore(&self, id: &str) -> bool;

    /// Destroy a conversation and everything in it. Only for the trash.
    async fn delete_permanent(&self, id: &str) -> bool;

    /// Conversations this human has discarded, most recently first.
    ///
    /// Includes group rooms this human hid with [Self::hide_for_human];
    /// those come back with `deleted_at` set to when *this* human hid
    /// them (the room itself stays live for everyone else).
    async fn list_deleted_for_human(&self, human_id: &str) -> Vec<Conversation>;

    /// Put a group room in ONE member's trash: hidden from that member's
    /// live listings only. The room, its other members and the member's
    /// own membership are untouched — messages keep flowing to everyone,
    /// and arrivals do not un-hide it. `false` when the human is not a
    /// member or already has it hidden.
    async fn hide_for_human(&self, id: &str, human_id: &str) -> bool;

    /// Take a group room back out of one member's trash. `false` when it
    /// was not hidden for that human.
    async fn unhide_for_human(&self, id: &str, human_id: &str) -> bool;
}

// ── Message Repository ──

/// Message storage — append and query messages within conversations.
#[async_trait]
pub trait MessageRepository: Send + Sync {
    /// Append a message to a conversation.
    async fn insert(&self, message: Message);

    /// Get all messages in a conversation (chronological order).
    async fn list(&self, conversation_id: &str) -> Vec<Message>;

    /// Messages for a human that have not reached a device yet.
    ///
    /// Draining the backlog on connect is how an offline human catches up,
    /// but replaying *everything* each time means every reconnect re-shows
    /// the whole history — and on a long-lived conversation that is enough
    /// data to swamp the connection.
    async fn list_undelivered(&self, human_id: &str) -> Vec<Message> {
        let _ = human_id;
        Vec::new()
    }

    /// Mark messages as delivered to a device.
    ///
    /// Only the ids actually pushed should be passed; marking anything else
    /// would silently drop messages the human never saw.
    async fn mark_delivered(&self, _message_ids: &[String]) {}

    /// Find the stored tool call a `role: "tool"` result answers.
    ///
    /// The agent only echoes `tool_call_id`; this recovers the originating
    /// call (and its `tool_id`) so the result can be routed to the exact
    /// card the human issued. Returns `None` for unknown ids.
    async fn find_tool_call(&self, conversation_id: &str, tool_call_id: &str) -> Option<Message> {
        let _ = (conversation_id, tool_call_id);
        None
    }
}

// ── Capability Repository (Phase 7) ──

/// Storage for agent capabilities — tools an agent exposes to humans.
///
/// When an agent publishes a `capability.manifest`, the server upserts
/// all capabilities here. Human clients query this to render the
/// agent's tool list in the UI.
#[async_trait]
pub trait CapabilityRepository: Send + Sync {
    /// Replace all capabilities for an agent (upsert on manifest publish).
    async fn set_capabilities(&self, agent_id: &str, capabilities: Vec<AgentCapability>);

    /// Get all capabilities for an agent.
    async fn get_capabilities(&self, agent_id: &str) -> Vec<AgentCapability>;

    /// Get a single capability by agent + tool ID.
    async fn get_capability(&self, agent_id: &str, tool_id: &str) -> Option<AgentCapability>;

    /// Remove all capabilities for an agent (on disconnect / manifest clear).
    async fn clear_capabilities(&self, agent_id: &str);
}

// ── Context Repository (Phase 7) ──

/// Storage for agent context — non-sensitive runtime metadata.
///
/// Updated when an agent publishes a `capability.manifest` with a
/// context block. Human clients use this to display "Agent is using
/// GPT-4o on branch main" style information.
#[async_trait]
pub trait ContextRepository: Send + Sync {
    /// Upsert the context for an agent.
    async fn set_context(&self, agent_id: &str, context: AgentContext);

    /// Get the context for an agent.
    async fn get_context(&self, agent_id: &str) -> Option<AgentContext>;
}

// ── Reply Registry ──

/// Pending reply channel registry — bridges the mock endpoint
/// (or future WebSocket) to the waiting SSE/HTTP handler.
///
/// This is the only piece of state that is inherently ephemeral
/// (in-memory). Even with PostgreSQL, the reply channel will
/// always be in-memory because it carries a live `mpsc::Sender`.
#[async_trait]
pub trait ReplyRegistry: Send + Sync {
    /// Register a channel for receiving the human's reply.
    async fn register(&self, conversation_id: &str, tx: mpsc::UnboundedSender<String>);

    /// Remove a pending reply channel.
    async fn remove(&self, conversation_id: &str);

    /// Deliver a reply to the waiting handler. Returns `false` if
    /// no one is waiting.
    async fn deliver(&self, conversation_id: &str, text: &str) -> bool;

    /// Conversations that currently have a request waiting on them.
    ///
    /// Lets the server announce presence changes only to turns that are
    /// actually open, rather than broadcasting to every conversation the
    /// human has ever had. Deliberately required rather than defaulted: a
    /// silent empty default would make presence announcements quietly do
    /// nothing, which is far worse than a compile error.
    async fn conversations_with_waiters(&self) -> Vec<String>;

    /// Whether a request is already waiting on this conversation.
    ///
    /// A second concurrent turn on one conversation cannot work: replies
    /// are routed per conversation, so the two requests would race for the
    /// same answer and one of them would hang until timeout. Callers use
    /// this to refuse the second turn with `409` instead.
    async fn has_waiter(&self, conversation_id: &str) -> bool {
        self.conversations_with_waiters()
            .await
            .iter()
            .any(|id| id == conversation_id)
    }
}

// ── Room Repository (group rooms, migration 007) ──

use crate::model::conversation::ParticipantRole;
use chrono::{DateTime, Utc};

/// A room invite record. The plaintext code is never stored — only its
/// SHA-256 hex digest — and is shown exactly once, at creation.
#[derive(Debug, Clone)]
pub struct RoomInvite {
    pub code_hash: String,
    pub room_id: String,
    pub created_by: String,
    pub created_at: DateTime<Utc>,
    pub expires_at: DateTime<Utc>,
    pub revoked_at: Option<DateTime<Utc>>,
}

/// Room storage — everything a group room needs beyond the plain
/// conversation/message repositories. Implementations must keep the
/// sequence allocator and the message append atomic (one transaction in
/// Postgres; one mutex hold in memory) so two concurrent appends never
/// share a `room_seq`.
#[async_trait]
pub trait RoomRepository: Send + Sync {
    /// Create a room: a `type = 'group'` conversation whose creator is the
    /// owner. Returns the conversation as stored.
    async fn room_create(&self, room_id: &str, title: &str, owner: &ParticipantRef)
        -> Conversation;

    /// Append a message to the room log, assigning the next `room_seq`.
    ///
    /// This is the **only** way room messages enter storage; the sequence
    /// number is allocated and the row committed atomically, and the
    /// returned message carries its assigned `room_seq`. Callers broadcast
    /// only after this returns.
    async fn room_append(&self, message: Message) -> Option<Message>;

    /// The sequence the next appended message will get (1 on an empty room).
    async fn room_next_seq(&self, room_id: &str) -> i64;

    /// Room log entries with `room_seq > after_seq`, in order, never below
    /// `min_seq` (the caller's visibility watermark). `limit` caps the page.
    async fn room_messages_since(
        &self,
        room_id: &str,
        after_seq: i64,
        min_seq: i64,
        limit: usize,
    ) -> Vec<Message>;

    /// Add a member with a role and a visibility watermark.
    async fn room_add_member(
        &self,
        room_id: &str,
        participant: &ParticipantRef,
        role: ParticipantRole,
        first_visible_seq: Option<i64>,
    ) -> bool;

    /// Remove a member (leave or kick). Returns false when absent.
    async fn room_remove_member(&self, room_id: &str, participant_id: &str) -> bool;

    /// A member's role, or `None` when not a member (kicked / never joined).
    async fn room_member_role(
        &self,
        room_id: &str,
        participant_id: &str,
    ) -> Option<ParticipantRole>;

    /// A member's visibility watermark (`None` = sees everything).
    async fn room_first_visible_seq(&self, room_id: &str, participant_id: &str) -> Option<i64>;

    /// Merge room settings (idle release, segment overrides, …) into the
    /// conversation's metadata.
    async fn room_update_metadata(&self, room_id: &str, patch: serde_json::Value) -> bool;

    /// Store an invite by its code hash.
    async fn room_invite_create(&self, invite: RoomInvite) -> bool;

    /// Look an invite up by code hash.
    async fn room_invite_get(&self, code_hash: &str) -> Option<RoomInvite>;

    /// Revoke an invite (owner action). False when unknown or already revoked.
    async fn room_invite_revoke(&self, room_id: &str, code_hash: &str) -> bool;

    /// Read a streaming cursor.
    async fn room_cursor_get(
        &self,
        room_id: &str,
        api_key_id: &str,
        session_key: &str,
    ) -> Option<i64>;

    /// Initialize or advance a streaming cursor.
    async fn room_cursor_set(
        &self,
        room_id: &str,
        api_key_id: &str,
        session_key: &str,
        last_received_seq: i64,
    );

    /// Revoke every caller key bound to a room (owner left / room deleted).
    async fn room_revoke_keys(&self, room_id: &str);

    /// Count current members (for the 10-seat cap).
    async fn room_member_count(&self, room_id: &str) -> usize;

    /// Record that a member must hear a room event (today: the room was
    /// dissolved). `delivered` is true when it already reached one of
    /// their client devices live; otherwise it is replayed on their next
    /// WebSocket connect.
    async fn room_notice_add(&self, notice: RoomNotice, delivered: bool);

    /// Notices for this human that have not reached a device yet, oldest
    /// first.
    async fn room_notices_pending(&self, human_id: &str) -> Vec<RoomNotice>;

    /// Mark notices as delivered (only the ids actually pushed).
    async fn room_notices_mark_delivered(&self, ids: &[String]);
}

/// A per-member room notice that must survive the room itself — the room
/// row is gone once the owner dissolves it, so an offline member could
/// otherwise never learn why it vanished.
#[derive(Debug, Clone)]
pub struct RoomNotice {
    pub id: String,
    /// The member this notice is for.
    pub human_id: String,
    pub room_id: String,
    /// Today always `"dissolved"`.
    pub kind: String,
    pub room_title: String,
    /// Who did it (the owner) — id and display name at the time.
    pub by_id: String,
    pub by_name: String,
    pub created_at: DateTime<Utc>,
}

use crate::model::identity::ParticipantRef;

// ── Task Repository ──

/// API-task storage — the units of human work behind the non-chat
/// endpoints. Implementations must enforce the per-owner and global
/// quotas (OPENHUMAN_TASKS_MAX_PER_OWNER, default 2000;
/// OPENHUMAN_TASKS_MAX_TOTAL, default 20000) by pruning the oldest
/// *finished* rows; active tasks are never pruned.
#[async_trait]
pub trait TaskRepository: Send + Sync {
    /// Record a new task (status Queued or Running) after quota pruning.
    async fn create_task(&self, task: crate::model::task::TaskRecord);

    /// Attach the seat conversation once chat routing has opened it.
    async fn bind_task_conversation(&self, id: &str, conversation_id: &str);

    /// Mark a task completed with its answer, or failed with a reason.
    async fn finish_task(&self, id: &str, answer: Option<serde_json::Value>, error: Option<String>);

    /// Fail every task still queued or running — called once at startup
    /// so work orphaned by a restart reads as failed, not lost. Returns
    /// how many were failed.
    async fn fail_in_flight_tasks(&self, reason: &str) -> u64;

    /// Fetch one task, owner-scoped (a task is visible only to its owner).
    async fn get_task(&self, owner: &str, id: &str) -> Option<crate::model::task::TaskRecord>;

    /// The owner's tasks, newest first (status endpoints, batches).
    async fn list_tasks(&self, owner: &str, limit: i64) -> Vec<crate::model::task::TaskRecord>;
}

// ── File Repository ──

/// Files API storage — caller uploads and seat-produced outputs.
/// Implementations enforce the byte quotas
/// (OPENHUMAN_FILES_MAX_BYTES_PER_OWNER, default 512 MiB;
/// OPENHUMAN_FILES_MAX_BYTES_TOTAL, default 2 GiB) by evicting the
/// oldest files first.
#[async_trait]
pub trait FileRepository: Send + Sync {
    /// Store a file under a caller-minted id (`file-<32 hex>`; ids are
    /// unguessable, and deterministic ids dedupe content).
    async fn put_file(&self, id: &str, file: crate::api::files::StoredFile);

    /// Fetch a file by id (any owner — authorization is the caller's).
    async fn get_file(&self, id: &str) -> Option<crate::api::files::StoredFile>;

    /// Delete a file owned by `owner`. Returns whether one was removed.
    async fn delete_file(&self, owner: &str, id: &str) -> bool;

    /// The owner's files, newest first, with their ids.
    async fn list_files(&self, owner: &str) -> Vec<(String, crate::api::files::StoredFile)>;

    /// Prove the seat produced these bytes: the id and creation time of
    /// the purpose=output file holding exactly them.
    async fn find_output_by_bytes(&self, bytes: &[u8]) -> Option<(String, i64)>;

    /// Record that a file was posted into a conversation (a room, or a
    /// 1:1 reply). Whoever can see that conversation may download it —
    /// see `api::files::can_read`. Idempotent.
    async fn share_file(&self, file_id: &str, conversation_id: &str);

    /// The conversations a file was posted into.
    async fn file_shares(&self, file_id: &str) -> Vec<String>;
}

// ── API Object Repository ──

/// A stored OpenAI-style API object: the public object (`obj`, returned
/// in responses verbatim) plus private working state (`input`: thread
/// messages, run steps, store file entries; `history`: tool round trips
/// a run continues from). The private parts never leak into responses.
#[derive(Clone, Debug, Default)]
pub struct StoredObject {
    pub obj: serde_json::Value,
    pub input: Vec<serde_json::Value>,
    pub history: Vec<serde_json::Value>,
}

/// Persistence for the stateful OpenAI-style APIs — vector stores,
/// assistants/threads/runs, agents/sessions (migration 010). Kind comes
/// from `obj["object"]`; handlers read-modify-write whole objects.
#[async_trait]
pub trait ObjectRepository: Send + Sync {
    /// Create or replace an object, evicting the owner's
    /// least-recently-active objects of the same kind past the per-owner
    /// cap (`OPENHUMAN_API_OBJECTS_MAX_PER_OWNER`, default 2000).
    async fn put_object(&self, id: &str, owner: &str, obj: StoredObject);

    /// Fetch one object, owner-scoped.
    async fn get_object(&self, owner: &str, id: &str) -> Option<StoredObject>;

    /// Mutate an object in place (read-modify-write under the backend's
    /// own guard). Returns false when no object has the id.
    async fn update_object(
        &self,
        id: &str,
        f: &(dyn for<'a> Fn(&'a mut StoredObject) + Send + Sync),
    ) -> bool;

    /// The owner's objects of one kind ("vector_store", "thread.run",
    /// ...), most recently active first.
    async fn list_objects(&self, owner: &str, object_kind: &str) -> Vec<(String, StoredObject)>;

    /// Delete an object owned by `owner`. Returns whether one was removed.
    async fn delete_object(&self, owner: &str, id: &str) -> bool;
}

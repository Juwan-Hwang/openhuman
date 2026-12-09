//! API Gateway — HTTP routes for OpenAI-compatible API + mock human endpoint.
//!
//! Phase 3: `POST /v1/chat/completions` (streaming + non-streaming)
//!          `POST /v1/mock/human-reply` (simulate human response)
//! Phase 10: `GET /v1/replies/{invocation_id}` (async reply polling)

pub mod adapters;
pub mod agents;
pub mod assistants;
pub mod audio;
pub mod auxiliary;
pub mod batches;
pub mod chatkit;
pub mod completions;
pub mod contacts;
pub mod decisions;
pub mod evals;
pub mod files;
pub mod history;
pub mod images;
pub mod library;
pub mod me;
pub mod mock;
pub mod moderations;
pub mod openai;
pub mod replies;
pub mod room_ingress;
pub mod rooms;
pub mod stored;
pub mod task;
pub mod uploads;
pub mod vector_stores;
pub mod videos;
pub mod webhooks;

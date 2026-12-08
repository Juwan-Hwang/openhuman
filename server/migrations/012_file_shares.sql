-- ═══════════════════════════════════════════════════════════
-- Migration 012 — files posted into conversations
-- ═══════════════════════════════════════════════════════════
-- A file is owned by the key that uploaded it. Once it is posted into a
-- group room (or attached to a 1:1 reply) everyone who can see that
-- conversation may download it: room members on /v1/files/:id/content,
-- the room's tool joiners on /rooms/:id/v1/files/:id/content, the 1:1
-- counterpart with their own key. One row per (file, conversation).
-- No FKs: a share outlives nothing it points at (a dissolved room simply
-- has no members left to read through it). Re-runnable.
-- Rollback: 012_file_shares_down.sql, by hand only.

CREATE TABLE IF NOT EXISTS file_shares (
    file_id          TEXT NOT NULL,
    conversation_id  TEXT NOT NULL,
    created_at       TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    PRIMARY KEY (file_id, conversation_id)
);

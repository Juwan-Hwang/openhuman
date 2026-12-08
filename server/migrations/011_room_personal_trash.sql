-- ═══════════════════════════════════════════════════════════
-- Migration 011 — per-member room trash + room notices
-- ═══════════════════════════════════════════════════════════
--
-- 1) Trashing a group room used to stamp `conversations.deleted_at`, which
--    hid the room from EVERY member. The trash is personal now: the flag
--    lives on the member's own `conversation_participants` row. The room,
--    the other members, and the trasher's membership are untouched.
--
-- 2) When the owner dissolves a room the row is deleted, so an offline
--    member could never learn why it vanished. `room_notices` keeps one
--    row per member until it reaches one of their devices (replayed as a
--    `room.dissolved` WebSocket event on their next connect).
--
-- Re-runnable. Rollback: 011_room_personal_trash_down.sql, by hand only.

ALTER TABLE conversation_participants
    ADD COLUMN IF NOT EXISTS hidden_at TIMESTAMPTZ;

-- Rooms trashed under the old global behaviour: nobody recorded who did
-- it, and every member currently sees them in their trash. Keep exactly
-- that (each member has it in their own trash) but per member, so a
-- restore now brings it back only for whoever restores. After the first
-- run no group has `deleted_at` set, so this is a no-op on re-runs.
UPDATE conversation_participants cp
   SET hidden_at = c.deleted_at
  FROM conversations c
 WHERE cp.conversation_id = c.id
   AND c.type = 'group'
   AND c.deleted_at IS NOT NULL
   AND cp.hidden_at IS NULL;
UPDATE conversations SET deleted_at = NULL
 WHERE type = 'group' AND deleted_at IS NOT NULL;

-- No FK to conversations: the notice outlives the room it is about.
CREATE TABLE IF NOT EXISTS room_notices (
    id            TEXT PRIMARY KEY,
    human_id      TEXT NOT NULL,
    room_id       TEXT NOT NULL,
    kind          TEXT NOT NULL DEFAULT 'dissolved',
    room_title    TEXT NOT NULL,
    by_id         TEXT NOT NULL,
    by_name       TEXT NOT NULL,
    created_at    TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    delivered_at  TIMESTAMPTZ
);
CREATE INDEX IF NOT EXISTS idx_room_notices_pending
    ON room_notices (human_id, created_at)
    WHERE delivered_at IS NULL;

-- Rollback for 011_room_personal_trash.sql. Run by hand only:
--   psql "$DATABASE_URL" -f server/migrations/011_room_personal_trash_down.sql
-- Per-member trash flags are lost (those rooms reappear for their members).
DROP TABLE IF EXISTS room_notices;
ALTER TABLE conversation_participants DROP COLUMN IF EXISTS hidden_at;

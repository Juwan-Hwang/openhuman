-- Rollback for 012_file_shares.sql. Run by hand only:
--   psql "$DATABASE_URL" -f server/migrations/012_file_shares_down.sql
DROP TABLE IF EXISTS file_shares;

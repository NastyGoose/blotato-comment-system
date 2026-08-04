-- Staleness gate for on-demand sync (ADR 0007 addendum). A dedicated column, not derived from `comments`
-- timestamps: those would conflate reply-posting time with sync time and never move for a post whose
-- live sync legitimately returns zero comments.
alter table posts add column if not exists last_synced_at timestamptz;

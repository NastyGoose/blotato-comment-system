-- Postgres B-tree index entries are capped at ~2704 bytes (1/3 of the default 8KB page). The original
-- idx_comments_reply_dedupe keyed on (account_id, parent_comment_id, text, created_at desc) put the
-- unbounded `text` column in the index key itself, so any reply longer than ~2600-2700 bytes of
-- incompressible text made the INSERT in insertPendingReply fail outright with
-- "index row size ... exceeds btree version 4 maximum 2704". Drop `text` from the index key; the
-- remaining three columns already narrow findRecentReply's candidate set to a handful of rows for one
-- specific reply target within the dedupe window, so the query's `text = $3` filter (unchanged) stays
-- a cheap residual check on that tiny row set without needing `text` indexed.
drop index idx_comments_reply_dedupe;

create index idx_comments_reply_dedupe
  on comments (account_id, parent_comment_id, created_at desc)
  where origin = 'reply';

BEGIN;
-- NULL means the producer predates attribution. Never backfill from request keys.
ALTER TABLE eighti.inbox_messages
  ADD COLUMN IF NOT EXISTS hive_protocol text CHECK (hive_protocol IN ('Plugin','Mailbox','A2A')),
  ADD COLUMN IF NOT EXISTS hive_source text;
ALTER TABLE IF EXISTS eighti.node_tasks
  ADD COLUMN IF NOT EXISTS hive_protocol text CHECK (hive_protocol = 'Plugin');
COMMIT;

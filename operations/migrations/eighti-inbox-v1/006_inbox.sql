-- Only the trusted binding authority may provision routes and sender grants.
-- Give the runtime SELECT on routes and grants, SELECT/INSERT and UPDATE
-- (acked_at) on messages. Revoke via expiry; never repoint a route.
BEGIN;
CREATE TABLE IF NOT EXISTS eighti.inbox_routes (
 tenant text NOT NULL, route_ref text NOT NULL, recipient text NOT NULL,
 thread_ref text NOT NULL, expires_at timestamptz NOT NULL,
 agent_ref text NOT NULL CHECK (btrim(agent_ref) <> ''),
 route_kind text NOT NULL CHECK (route_kind IN ('agent','thread')),
 label text NOT NULL CHECK (length(label) BETWEEN 1 AND 120),
 CHECK ((route_kind='agent' AND thread_ref='') OR (route_kind='thread' AND btrim(thread_ref)<>'')),
 CHECK (length(route_ref) BETWEEN 1 AND 128),
 PRIMARY KEY (tenant, route_ref), UNIQUE (tenant, route_ref, recipient, thread_ref)
);
CREATE TABLE IF NOT EXISTS eighti.inbox_grants (
 tenant text NOT NULL, route_ref text NOT NULL, sender text NOT NULL, expires_at timestamptz NOT NULL,
 PRIMARY KEY (tenant, route_ref, sender),
 FOREIGN KEY (tenant, route_ref) REFERENCES eighti.inbox_routes
);
CREATE TABLE IF NOT EXISTS eighti.inbox_messages (
 message_ref text PRIMARY KEY, tenant text NOT NULL, sender text NOT NULL,
 request_key text NOT NULL, route_ref text NOT NULL, recipient text NOT NULL,
 thread_ref text NOT NULL, body text NOT NULL, reply_to text REFERENCES eighti.inbox_messages(message_ref), created_at timestamptz NOT NULL DEFAULT now(),
 acked_at timestamptz, UNIQUE (tenant, sender, request_key),
 FOREIGN KEY (tenant, route_ref, recipient, thread_ref)
 REFERENCES eighti.inbox_routes (tenant, route_ref, recipient, thread_ref)
);
CREATE INDEX IF NOT EXISTS inbox_pending ON eighti.inbox_messages
 (tenant, recipient, route_ref, created_at, message_ref) WHERE acked_at IS NULL;
COMMIT;

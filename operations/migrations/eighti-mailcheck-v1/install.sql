\set ON_ERROR_STOP on
\set VERBOSITY terse
\set QUIET on
\pset format unaligned
\pset tuples_only on
BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY;
SET LOCAL statement_timeout='8s';
SET LOCAL lock_timeout='1s';
SET LOCAL search_path=pg_catalog;
-- Pin tenant, exact workload, broker reference and provider account as one tuple.
-- No user IDs, email addresses, broker references or credentials in output.
WITH expected(agent,pin) AS (VALUES
 ('solaris','b36b855bde5014f093ee2435dccacd875d2a4b57c1f9805da9272869b1722cb1'),
 ('zenith','a031cb9a671d0bce2c0a8bb3ae94661abc948e64befb4f60b374aac0921f5c97')
), checked AS (
 SELECT e.agent, count(c.ref)=1 AS ready FROM expected AS e
 LEFT JOIN tenant_runtime.collaboration_connections AS c
   ON c.tenant='re8ch' AND c.workload_subject<>''
  AND c.state='Ready' AND c.expires>extract(epoch FROM statement_timestamp())
  AND c.scopes::jsonb @> '["mail.read","mail.send"]'::jsonb
  AND c.workload_subject ~ '^[0-9a-f-]{36}$'
  AND c.provider_credential_ref ~ '^credential://stalwart/re8ch/[0-9a-f]{32}$'
  AND e.pin=encode(sha256(convert_to(c.tenant||'|'||c.workload_subject||'|'||
              c.provider_credential_ref||'|'||c.account_id,'UTF8')),'hex')
 GROUP BY e.agent
)
SELECT json_object_agg(agent,ready ORDER BY agent) FROM checked;
ROLLBACK;

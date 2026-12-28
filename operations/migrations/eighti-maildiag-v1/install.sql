\set ON_ERROR_STOP on
\set VERBOSITY terse
\set QUIET on
\pset format unaligned
\pset tuples_only on
BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY;
SET LOCAL statement_timeout='8s';
SET LOCAL lock_timeout='1s';
SET LOCAL search_path=pg_catalog;
-- Never report provider identifiers, third-party principals, row counts or dates.
WITH expected(agent,principal,provider,account) AS (VALUES
 ('solaris','61c99dc3746cb5d36aad4b3ed43acac3c9dade59bb50e6de0922ddf1b4d20b5a','895d97e456371c84383aec3db056a6c6229aa14fa66187f44d045360fff2f411','efd08ae3daca404fc87be1f2f1688324f9081791f44c8ddfdab743f5a012db1a'),
 ('zenith','876e181d79e7188c534a507dc9bdfc681db79fcc972eb22e3bfab269f05bacbf','6f441056a3a55345f771ac9eb382d5a7e51721f53a4ae692fe3e662d708a3f20','c7243c117b667f02654f9679b33d47afde31740f83ef782ae276288e91e4abfd')
), matched AS (
 SELECT e.agent, c.state, c.expires, c.scopes,
   h.workload=e.principal AS delegated,
   h.owner=e.principal AS owned,
   h.provider=e.provider AS linked,
   encode(sha256(convert_to('re8ch|'||c.workload_subject||'|'||c.account_id,'UTF8')),'hex')=e.account AS acct
 FROM tenant_runtime.collaboration_connections c
 CROSS JOIN LATERAL (SELECT
   encode(sha256(convert_to('re8ch|'||c.workload_subject,'UTF8')),'hex') AS workload,
   encode(sha256(convert_to('re8ch|'||c.subject,'UTF8')),'hex') AS owner,
   encode(sha256(convert_to('re8ch|'||c.provider_credential_ref,'UTF8')),'hex') AS provider) h
 JOIN expected e ON h.workload=e.principal OR (h.owner=e.principal AND h.provider=e.provider)
 WHERE c.tenant='re8ch'
), product AS (
 SELECT e.agent, c.state, c.expires_at, c.scopes,
   encode(sha256(convert_to('re8ch|'||c.provider_credential_ref,'UTF8')),'hex')=e.provider AS linked,
   encode(sha256(convert_to('re8ch|'||c.subject||'|'||c.account_id,'UTF8')),'hex')=e.account AS acct
 FROM eighti.collaboration_connections c JOIN expected e
 ON encode(sha256(convert_to('re8ch|'||c.subject,'UTF8')),'hex')=e.principal
 WHERE c.tenant='re8ch'
)
SELECT json_build_object(
 'billing',current_database()='re8ch_billing',
 'primary',NOT pg_is_in_recovery(),
 'runtimeRole',to_regrole('mcp_catalog_runtime') IS NOT NULL,
 'schemaUsage',coalesce(has_schema_privilege(to_regrole('mcp_catalog_runtime')::oid,'tenant_runtime','USAGE'),false),
 'canSelect',coalesce(has_table_privilege(to_regrole('mcp_catalog_runtime')::oid,'tenant_runtime.collaboration_connections','SELECT'),false),
 'canInsert',coalesce(has_table_privilege(to_regrole('mcp_catalog_runtime')::oid,'tenant_runtime.collaboration_connections','INSERT'),false),
 'canUpdate',coalesce(has_table_privilege(to_regrole('mcp_catalog_runtime')::oid,'tenant_runtime.collaboration_connections','UPDATE'),false),
 'rowSecurity',(SELECT relrowsecurity FROM pg_class WHERE oid='tenant_runtime.collaboration_connections'::regclass),
 'workloadColumn',EXISTS(SELECT FROM pg_attribute WHERE attrelid='tenant_runtime.collaboration_connections'::regclass AND attname='workload_subject' AND NOT attisdropped),
 'providerColumn',EXISTS(SELECT FROM pg_attribute WHERE attrelid='tenant_runtime.collaboration_connections'::regclass AND attname='provider_credential_ref' AND NOT attisdropped),
 'indexed',EXISTS(SELECT FROM pg_index WHERE indrelid='tenant_runtime.collaboration_connections'::regclass
    AND indexrelid=to_regclass('tenant_runtime.collaboration_workload_owner')
    AND indisvalid AND indisunique AND indisready),
 'agents',json_object_agg(e.agent,json_build_object(
   'noWorkload',NOT EXISTS(SELECT FROM matched WHERE agent=e.agent AND delegated),
   'occupied',EXISTS(SELECT FROM matched WHERE agent=e.agent AND delegated AND state<>'Revoked'),
   'revoked',EXISTS(SELECT FROM matched WHERE agent=e.agent AND delegated AND state='Revoked'),
   'ownerOnly',EXISTS(SELECT FROM matched WHERE agent=e.agent AND owned AND linked AND NOT delegated AND state<>'Revoked'),
   'otherOwner',EXISTS(SELECT FROM matched WHERE agent=e.agent AND delegated AND NOT owned AND state<>'Revoked'),
   'providerMismatch',EXISTS(SELECT FROM matched WHERE agent=e.agent AND delegated AND NOT linked AND state<>'Revoked'),
   'accountMismatch',EXISTS(SELECT FROM matched WHERE agent=e.agent AND delegated AND NOT acct AND state<>'Revoked'),
   'notReady',EXISTS(SELECT FROM matched WHERE agent=e.agent AND delegated AND state NOT IN ('Ready','Revoked')),
   'readyExpired',EXISTS(SELECT FROM matched WHERE agent=e.agent AND delegated AND state='Ready' AND expires<=extract(epoch FROM statement_timestamp())),
   'scopeMissing',EXISTS(SELECT FROM matched WHERE agent=e.agent AND delegated AND state='Ready' AND NOT scopes::jsonb @> '["mail.read","mail.send"]'::jsonb),
   'qualifies',EXISTS(SELECT FROM matched WHERE agent=e.agent AND delegated AND linked AND acct AND state='Ready'
       AND expires>extract(epoch FROM statement_timestamp()) AND scopes::jsonb @> '["mail.read","mail.send"]'::jsonb),
   'productRecord',EXISTS(SELECT FROM product WHERE agent=e.agent),
   'productReady',EXISTS(SELECT FROM product WHERE agent=e.agent AND linked AND acct AND state='Ready'
       AND expires_at>statement_timestamp() AND scopes @> '["mail.read","mail.send"]'::jsonb)
 ) ORDER BY e.agent)) FROM expected e;
ROLLBACK;

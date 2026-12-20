\set ON_ERROR_STOP on
\set VERBOSITY terse
\connect re8ch_identity
BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY;
SET LOCAL statement_timeout='10s';
-- UserHub verifies the UUID subject. Do not infer it from the public alias.
WITH expected(id,alias) AS (VALUES
 ('a5881e3d-c8ca-4662-9d0f-bd41b3e79dcd'::uuid,'aurora'),
 ('789281c2-4061-4e77-b9fd-39d7cec19a86'::uuid,'eclipse'),
 ('01c1f48a-4dbb-41c3-b40f-91eaf95601d3'::uuid,'magnetar'),
 ('684ba73e-9b76-4304-a596-b1b79369503c'::uuid,'nebula'),
 ('c0205824-f743-4fb2-829e-fc5787c37332'::uuid,'pulsar'),
 ('45904ee8-df18-48f2-b5aa-0366a8631a47'::uuid,'quasar'),
 ('c5eb8c4e-b5df-4fdb-85d8-ef0efabe1f82'::uuid,'redshift'),
 ('8336188a-26d4-4f98-98e8-04a4afda6bd3'::uuid,'solaris'),
 ('89231e9b-a323-4034-80a3-c04e068269f7'::uuid,'supernova'),
 ('719d72b1-ce78-467a-9cdf-76c852ebf379'::uuid,'zenith')
)
SELECT jsonb_object_agg(e.alias,e.id) AS accounts
FROM expected e
JOIN core.managed_admin_agent_targets t ON t.user_id=e.id AND t.email=e.alias||'@re8ch.com'
JOIN auth.users u ON u.id=t.user_id AND lower(u.email)=t.email
JOIN core.organization_members m ON m.user_id=u.id AND m.tenant_ref='re8ch'
JOIN core.organizations o USING (tenant_ref)
WHERE m.status='active' AND o.status='active' AND u.deleted_at IS NULL
 AND (u.banned_until IS NULL OR u.banned_until<=now())
HAVING count(*)=10 AND count(DISTINCT e.id)=10 AND count(DISTINCT e.alias)=10
\gset
COMMIT;
\connect re8ch_billing
BEGIN ISOLATION LEVEL SERIALIZABLE;
SET LOCAL lock_timeout='3s';
SET LOCAL statement_timeout='20s';
SELECT pg_advisory_xact_lock(732846103);
DO $$
BEGIN
 IF current_user<>'supabase_admin' OR current_database()<>'re8ch_billing' OR pg_is_in_recovery()
    OR pg_has_role('eighti_owner','SET')
    OR NOT pg_has_role('mcp_catalog_runtime','eighti_runtime','USAGE')
    OR (SELECT nspowner FROM pg_namespace WHERE nspname='eighti') IS DISTINCT FROM 'eighti_owner'::regrole
    OR EXISTS (SELECT FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
       WHERE n.nspname='eighti' AND c.relname IN ('inbox_routes','inbox_grants','inbox_messages','inbox_pending'))
 THEN RAISE EXCEPTION 'unexpected supplier, role, or prior inbox installation'; END IF;
END $$;
GRANT eighti_owner TO CURRENT_USER WITH ADMIN FALSE, INHERIT FALSE, SET TRUE GRANTED BY CURRENT_USER;
SET LOCAL ROLE eighti_owner;
@migration@
REVOKE ALL ON eighti.inbox_routes,eighti.inbox_grants,eighti.inbox_messages FROM PUBLIC,eighti_runtime;
GRANT SELECT ON eighti.inbox_routes,eighti.inbox_grants TO eighti_runtime;
GRANT SELECT,INSERT,UPDATE(acked_at) ON eighti.inbox_messages TO eighti_runtime;
INSERT INTO eighti.inbox_routes(tenant,route_ref,recipient,thread_ref,expires_at,agent_ref,route_kind,label)
 SELECT 're8ch','direct:centurion-'||alias,subject,'',now()+interval '168 hours',
        'centurion-'||alias,'agent',initcap(alias)
 FROM jsonb_each_text(:'accounts'::jsonb) AS account(alias,subject);
INSERT INTO eighti.inbox_grants(tenant,route_ref,sender,expires_at)
 SELECT a.tenant,a.route_ref,b.recipient,a.expires_at FROM eighti.inbox_routes a
 JOIN eighti.inbox_routes b ON a.tenant=b.tenant AND a.recipient<>b.recipient
 WHERE a.tenant='re8ch' AND a.agent_ref IN ('centurion-aurora','centurion-eclipse')
 AND b.agent_ref IN ('centurion-aurora','centurion-eclipse');
DO $$
BEGIN
 IF (SELECT count(*) FROM eighti.inbox_routes)<>10 OR (SELECT count(*) FROM eighti.inbox_grants)<>2
    OR EXISTS(SELECT FROM eighti.inbox_messages)
    OR has_table_privilege('mcp_catalog_runtime','eighti.inbox_routes','INSERT,UPDATE,DELETE')
    OR has_table_privilege('mcp_catalog_runtime','eighti.inbox_grants','INSERT,UPDATE,DELETE')
    OR has_table_privilege('mcp_catalog_runtime','eighti.inbox_messages','UPDATE,DELETE')
    OR NOT has_column_privilege('mcp_catalog_runtime','eighti.inbox_messages','acked_at','UPDATE')
 THEN RAISE EXCEPTION 'inbox grants differ'; END IF;
END $$;
RESET ROLE;
REVOKE eighti_owner FROM CURRENT_USER GRANTED BY CURRENT_USER;
DO $$
BEGIN
 IF pg_has_role('eighti_owner','SET') THEN RAISE EXCEPTION 'residual owner access'; END IF;
END $$;
COMMIT;

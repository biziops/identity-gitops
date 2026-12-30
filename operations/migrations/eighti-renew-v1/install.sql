\set ON_ERROR_STOP on
\set VERBOSITY terse
\connect re8ch_identity
BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY;
SET LOCAL statement_timeout='10s';
-- UserHub verifies the UUID subject. Do not infer it from the public alias.
WITH expected(id,alias) AS (VALUES
 ('789281c2-4061-4e77-b9fd-39d7cec19a86'::uuid,'eclipse'),
 ('a5881e3d-c8ca-4662-9d0f-bd41b3e79dcd'::uuid,'aurora')
)
SELECT jsonb_object_agg(e.alias,e.id) AS accounts
FROM expected e
JOIN core.managed_admin_agent_targets t ON t.user_id=e.id AND t.email=e.alias||'@re8ch.com'
JOIN auth.users u ON u.id=t.user_id AND lower(u.email)=t.email
JOIN core.organization_members m ON m.user_id=u.id AND m.tenant_ref='re8ch'
JOIN core.organizations o USING (tenant_ref)
WHERE m.status='active' AND o.status='active' AND u.deleted_at IS NULL
 AND (u.banned_until IS NULL OR u.banned_until<=now())
HAVING count(*)=2 AND count(DISTINCT e.id)=2 AND count(DISTINCT e.alias)=2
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
 THEN RAISE EXCEPTION 'unexpected supplier, role or inbox ownership'; END IF;
END $$;
GRANT eighti_owner TO CURRENT_USER WITH ADMIN FALSE, INHERIT FALSE, SET TRUE GRANTED BY CURRENT_USER;
SET LOCAL ROLE eighti_owner;
-- Fixed expiry prevents a delayed release from creating an unbounded lease.
SELECT set_config('eighti.verified_peers', :'accounts', true) IS NOT NULL AS verified;
DO $$
DECLARE
 accounts jsonb := current_setting('eighti.verified_peers')::jsonb;
 deadline timestamptz := '2027-01-06 09:00:00+00';
 affected integer;
BEGIN
 IF has_table_privilege('mcp_catalog_runtime','eighti.inbox_routes','INSERT,UPDATE,DELETE')
    OR has_table_privilege('mcp_catalog_runtime','eighti.inbox_grants','INSERT,UPDATE,DELETE') THEN RAISE EXCEPTION 'unexpected runtime rights'; END IF;
 IF deadline<=now() OR deadline>now()+interval '168 hours' THEN
  RAISE EXCEPTION 'outside reviewed peer trial';
 END IF;
 LOCK TABLE eighti.inbox_routes, eighti.inbox_grants IN SHARE ROW EXCLUSIVE MODE;
 -- Extending a route must not reactivate a dormant third-party grant.
 IF EXISTS(SELECT FROM eighti.inbox_routes r JOIN eighti.inbox_grants g USING(tenant,route_ref)
     WHERE r.tenant='re8ch' AND r.route_ref IN ('direct:centurion-aurora','direct:centurion-eclipse')
       AND r.expires_at<deadline AND g.expires_at>greatest(now(),r.expires_at))
 THEN RAISE EXCEPTION 'dormant grant requires separate review'; END IF;
 -- Only extend existing reciprocal grants that expired with the original routes.
 UPDATE eighti.inbox_grants g SET expires_at=deadline
 FROM jsonb_each_text(accounts) AS a(alias,subject)
 JOIN jsonb_each_text(accounts) AS b(alias,subject) ON a.alias<>b.alias
 WHERE g.tenant='re8ch' AND g.route_ref='direct:centurion-'||a.alias
 AND g.sender=b.subject AND g.expires_at<=now() AND g.expires_at=(
    SELECT original.expires_at FROM eighti.inbox_routes original WHERE original.tenant=g.tenant AND original.route_ref=g.route_ref);
 GET DIAGNOSTICS affected = ROW_COUNT;
 IF affected<>2 THEN RAISE EXCEPTION 'expected exactly two peer grants'; END IF;
 UPDATE eighti.inbox_routes r SET expires_at=greatest(r.expires_at,deadline)
 FROM jsonb_each_text(accounts) AS a(alias,subject)
 WHERE r.tenant='re8ch' AND r.route_kind='agent' AND r.thread_ref=''
   AND r.route_ref='direct:centurion-'||a.alias AND r.agent_ref='centurion-'||a.alias
   AND r.recipient=a.subject;
 GET DIAGNOSTICS affected = ROW_COUNT;
 IF affected<>2 THEN RAISE EXCEPTION 'reviewed recipients differ'; END IF;
END $$;
RESET ROLE;
REVOKE eighti_owner FROM CURRENT_USER GRANTED BY CURRENT_USER;
DO $$
BEGIN
 IF pg_has_role('eighti_owner','SET') THEN RAISE EXCEPTION 'residual owner access'; END IF;
END $$;
COMMIT;

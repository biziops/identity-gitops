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
SELECT jsonb_object_agg(e.alias,e.id) AS accounts,
       jsonb_object_agg(e.alias, EXISTS(
          SELECT 1 FROM core.managed_admin_agent_targets t
          JOIN auth.users u ON u.id=t.user_id AND lower(u.email)=t.email
          JOIN core.organization_members m ON m.user_id=u.id AND m.tenant_ref='re8ch'
          JOIN core.organizations o USING (tenant_ref)
          WHERE t.user_id=e.id AND t.email=e.alias||'@re8ch.com'
           AND m.status='active' AND o.status='active' AND u.deleted_at IS NULL
           AND (u.banned_until IS NULL OR u.banned_until<=now())
       )) AS eligible
FROM expected e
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
 THEN RAISE EXCEPTION 'unexpected supplier, role or inbox ownership'; END IF;
END $$;
GRANT eighti_owner TO CURRENT_USER WITH ADMIN FALSE, INHERIT FALSE, SET TRUE GRANTED BY CURRENT_USER;
SET LOCAL ROLE eighti_owner;

SELECT set_config('eighti.verified_peers', :'accounts', true) IS NOT NULL AS verified,
       set_config('eighti.active_peers', :'eligible', true) IS NOT NULL AS checked;
LOCK TABLE eighti.inbox_routes, eighti.inbox_grants IN SHARE ROW EXCLUSIVE MODE;
-- Record only the last deadline written by this reconciler. Absent or altered
-- grants on a subsequent pass are explicit withdrawals. Do not restore them.
CREATE TABLE IF NOT EXISTS eighti.direct_lease_v1 (
 route_ref text NOT NULL, sender text NOT NULL, deadline timestamptz NOT NULL,
 PRIMARY KEY (route_ref,sender)
);
REVOKE ALL ON eighti.direct_lease_v1 FROM PUBLIC,eighti_runtime;
DO $$
DECLARE
 accounts jsonb := current_setting('eighti.verified_peers')::jsonb;
 eligible jsonb := current_setting('eighti.active_peers')::jsonb;
 previous timestamptz;
 observed timestamptz;
 desired timestamptz;
 member record;
 peer record;
 route text;
 live_count int := 0;
BEGIN
 IF has_table_privilege('mcp_catalog_runtime','eighti.inbox_routes','INSERT,UPDATE,DELETE')
    OR has_table_privilege('mcp_catalog_runtime','eighti.inbox_grants','INSERT,UPDATE,DELETE')
    OR has_table_privilege('mcp_catalog_runtime','eighti.direct_lease_v1','INSERT,UPDATE,DELETE')
 THEN RAISE EXCEPTION 'unexpected runtime rights'; END IF;
 FOR member IN SELECT * FROM jsonb_each_text(accounts) LOOP
  route := 'direct:centurion-'||member.key;
  SELECT r.expires_at INTO STRICT observed FROM eighti.inbox_routes r
   WHERE r.tenant='re8ch' AND r.route_ref=route AND r.agent_ref='centurion-'||member.key
   AND r.route_kind='agent' AND r.thread_ref='' AND r.recipient=member.value;
  -- Empty sender denotes the route lease. A manually changed route is left alone.
  SELECT l.deadline INTO previous FROM eighti.direct_lease_v1 l
   WHERE l.route_ref=route AND l.sender='';
  IF FOUND AND previous<>observed THEN CONTINUE; END IF;
  IF previous IS NULL OR observed<now()+interval '1 day' THEN
   IF EXISTS (SELECT FROM eighti.inbox_grants g WHERE g.tenant='re8ch' AND g.route_ref=route
       AND g.expires_at>greatest(now(),observed)
       AND NOT EXISTS (SELECT FROM jsonb_each_text(accounts) a WHERE a.value=g.sender AND a.key<>member.key))
   THEN RAISE EXCEPTION 'dormant external grant requires review'; END IF;
   observed := greatest(observed,now()+interval '7 days');
   UPDATE eighti.inbox_routes SET expires_at=observed WHERE tenant='re8ch' AND route_ref=route;
   INSERT INTO eighti.direct_lease_v1 VALUES(route,'',observed)
    ON CONFLICT(route_ref,sender) DO UPDATE SET deadline=excluded.deadline;
  END IF;
  FOR peer IN SELECT * FROM jsonb_each_text(accounts) WHERE key<>member.key LOOP
   SELECT l.deadline INTO previous FROM eighti.direct_lease_v1 l
      WHERE l.route_ref=route AND l.sender=peer.value;
   SELECT g.expires_at INTO observed FROM eighti.inbox_grants g
      WHERE g.tenant='re8ch' AND g.route_ref=route AND g.sender=peer.value;
   IF previous IS NOT NULL AND previous IS DISTINCT FROM observed THEN CONTINUE; END IF;
   IF (eligible->>member.key)::boolean AND (eligible->>peer.key)::boolean THEN
    desired := CASE WHEN observed IS NULL OR observed<now()+interval '1 day'
                    THEN now()+interval '2 days' ELSE observed END;
    live_count := live_count+1;
   ELSE
    desired := least(observed,now());
   END IF;
   IF desired IS DISTINCT FROM observed THEN
    INSERT INTO eighti.inbox_grants VALUES('re8ch',route,peer.value,desired)
      ON CONFLICT(tenant,route_ref,sender) DO UPDATE SET expires_at=excluded.expires_at;
   END IF;
   IF previous IS DISTINCT FROM desired THEN
    INSERT INTO eighti.direct_lease_v1 VALUES(route,peer.value,desired)
     ON CONFLICT(route_ref,sender) DO UPDATE SET deadline=excluded.deadline;
   END IF;
  END LOOP;
 END LOOP;
 RAISE NOTICE 'verified direct grants: %',live_count;
END $$;
RESET ROLE;
REVOKE eighti_owner FROM CURRENT_USER GRANTED BY CURRENT_USER;
DO $$
BEGIN
 IF pg_has_role('eighti_owner','SET') THEN RAISE EXCEPTION 'residual owner access'; END IF;
END $$;
COMMIT;

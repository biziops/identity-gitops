BEGIN ISOLATION LEVEL SERIALIZABLE;
-- 8iops/agent-gitops@6c7b9dcd24e0686f4e6bc6df4b3c1e25a90ad60b migration 004
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '30s';
SELECT pg_advisory_xact_lock(732846103);
DO $gate$
BEGIN
 IF current_database()<>'re8ch_billing' OR (current_user NOT IN ('supabase_admin','postgres') OR pg_is_in_recovery()) THEN RAISE EXCEPTION 'unexpected target'; END IF;
 IF (SELECT count(*) FROM pg_tables WHERE schemaname='eighti' AND tableowner='eighti_owner')<>8 OR
    (SELECT count(*) FROM pg_attribute a JOIN pg_class c ON a.attrelid=c.oid JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname='eighti' AND c.relname='agent_sessions' AND a.attname IN ('reported_state','status_started_at') AND NOT a.attisdropped AND a.attnotnull)<>2 THEN RAISE EXCEPTION 'baseline differs'; END IF;
 IF to_regrole('eighti_migrator') IS NULL OR NOT pg_has_role('mcp_catalog_runtime','eighti_runtime','MEMBER') THEN RAISE EXCEPTION 'missing runtime grant'; END IF;
END $gate$;
DO $guard$
DECLARE item text; executor oid := current_user::regrole;
BEGIN
 IF current_database()<>'re8ch_billing' OR current_user NOT IN ('supabase_admin','postgres') THEN RAISE EXCEPTION 'unreviewed database/executor'; END IF;
 IF NOT EXISTS(SELECT FROM pg_roles WHERE rolname='mcp_catalog_runtime' AND rolcanlogin AND NOT (rolsuper OR rolcreatedb OR rolcreaterole OR rolreplication OR rolbypassrls)) THEN RAISE EXCEPTION 'unexpected transitional runtime identity'; END IF;
 FOREACH item IN ARRAY ARRAY['eighti_owner','eighti_migrator','eighti_runtime'] LOOP
  IF EXISTS(SELECT FROM pg_roles WHERE rolname=item AND (rolcanlogin OR rolsuper OR rolcreatedb OR rolcreaterole OR rolreplication OR rolbypassrls)) THEN RAISE EXCEPTION 'elevated product role %',item; END IF;
 END LOOP;
 IF EXISTS(SELECT FROM pg_auth_members WHERE roleid IN ('eighti_owner'::regrole,'eighti_migrator'::regrole,'eighti_runtime'::regrole) AND NOT (
  (member=executor AND grantor=10 AND admin_option AND NOT inherit_option AND NOT set_option)
  OR (roleid='eighti_owner'::regrole AND member='eighti_migrator'::regrole AND grantor=executor AND NOT admin_option AND NOT inherit_option AND set_option)
  OR (roleid='eighti_runtime'::regrole AND member='mcp_catalog_runtime'::regrole AND grantor=executor AND NOT admin_option AND inherit_option AND NOT set_option)))
  OR EXISTS(SELECT FROM pg_auth_members WHERE member IN ('eighti_owner'::regrole,'eighti_migrator'::regrole,'eighti_runtime'::regrole) AND NOT(roleid='eighti_owner'::regrole AND member='eighti_migrator'::regrole)) THEN RAISE EXCEPTION 'unexpected product role membership'; END IF;
 IF EXISTS(SELECT FROM pg_namespace WHERE nspname='eighti' AND nspowner<>'eighti_owner'::regrole)
 OR EXISTS(SELECT FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname='eighti' AND (c.relowner<>'eighti_owner'::regrole OR (c.relkind='r' AND c.relname NOT IN ('dynamic_skills','agent_sessions','operations','mutation_plans','collaboration_connections','catalog_revisions','catalog_heads','catalog_audiences')))) THEN RAISE EXCEPTION 'foreign product schema or relation'; END IF;
 IF pg_has_role('mcp_catalog_runtime','eighti_owner','MEMBER') OR pg_has_role('mcp_catalog_runtime','eighti_migrator','MEMBER')
 OR (to_regnamespace('eighti') IS NOT NULL AND has_schema_privilege('mcp_catalog_runtime',to_regnamespace('eighti'),'CREATE')) THEN RAISE EXCEPTION 'transitional login has migration authority'; END IF;
 -- Only exact product tables and their PostgreSQL-owned index/TOAST closure exist.
 IF EXISTS(SELECT FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
   WHERE n.nspname='eighti' AND NOT (
    (c.relkind='r' AND c.relname IN ('dynamic_skills','agent_sessions','operations','mutation_plans','collaboration_connections','catalog_revisions','catalog_heads','catalog_audiences'))
    OR (c.relkind='i' AND EXISTS(SELECT FROM pg_index i JOIN pg_class t ON t.oid=i.indrelid WHERE i.indexrelid=c.oid AND t.relnamespace=n.oid AND t.relname IN ('dynamic_skills','agent_sessions','operations','mutation_plans','collaboration_connections','catalog_revisions','catalog_heads','catalog_audiences')))))
 OR EXISTS(SELECT FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE n.nspname='eighti')
 OR EXISTS(SELECT FROM pg_type t JOIN pg_namespace n ON n.oid=t.typnamespace WHERE n.nspname='eighti' AND NOT (
   (t.typtype='c' AND EXISTS(SELECT FROM pg_class c WHERE c.oid=t.typrelid AND c.relnamespace=n.oid AND c.relkind='r' AND c.relname IN ('dynamic_skills','agent_sessions','operations','mutation_plans','collaboration_connections','catalog_revisions','catalog_heads','catalog_audiences')))
   OR (t.typelem<>0 AND EXISTS(SELECT FROM pg_type b JOIN pg_class c ON c.oid=b.typrelid WHERE b.oid=t.typelem AND b.typarray=t.oid AND c.relnamespace=n.oid AND c.relkind='r' AND c.relname IN ('dynamic_skills','agent_sessions','operations','mutation_plans','collaboration_connections','catalog_revisions','catalog_heads','catalog_audiences'))))) THEN RAISE EXCEPTION 'unknown product object'; END IF;
 IF EXISTS(SELECT FROM pg_class c WHERE c.relowner IN ('eighti_owner'::regrole,'eighti_migrator'::regrole,'eighti_runtime'::regrole) AND NOT (
  c.relowner='eighti_owner'::regrole AND (
   (c.relnamespace=to_regnamespace('eighti') AND c.relkind='r' AND c.relname IN ('dynamic_skills','agent_sessions','operations','mutation_plans','collaboration_connections','catalog_revisions','catalog_heads','catalog_audiences'))
   OR EXISTS(SELECT FROM pg_class t WHERE t.relnamespace=to_regnamespace('eighti') AND t.relkind='r' AND t.relname IN ('dynamic_skills','agent_sessions','operations','mutation_plans','collaboration_connections','catalog_revisions','catalog_heads','catalog_audiences') AND (
    c.oid=t.reltoastrelid OR EXISTS(SELECT FROM pg_index i WHERE i.indexrelid=c.oid AND i.indrelid IN (t.oid,t.reltoastrelid)))))))
 OR EXISTS(SELECT FROM pg_namespace WHERE nspowner IN ('eighti_owner'::regrole,'eighti_migrator'::regrole,'eighti_runtime'::regrole) AND NOT(nspname='eighti' AND nspowner='eighti_owner'::regrole))
 OR EXISTS(SELECT FROM pg_proc WHERE proowner IN ('eighti_owner'::regrole,'eighti_migrator'::regrole,'eighti_runtime'::regrole))
 OR EXISTS(SELECT FROM pg_database WHERE datdba IN ('eighti_owner'::regrole,'eighti_migrator'::regrole,'eighti_runtime'::regrole))
 OR EXISTS(SELECT FROM pg_class c CROSS JOIN LATERAL aclexplode(c.relacl) a WHERE a.grantee IN ('eighti_owner'::regrole,'eighti_migrator'::regrole,'eighti_runtime'::regrole) AND NOT (
  c.relnamespace=to_regnamespace('eighti') AND c.relkind='r' AND c.relname IN ('dynamic_skills','agent_sessions','operations','mutation_plans','collaboration_connections','catalog_revisions','catalog_heads','catalog_audiences') AND (
   a.grantee='eighti_owner'::regrole OR (a.grantee='eighti_runtime'::regrole AND a.privilege_type IN ('SELECT','INSERT','UPDATE','DELETE') AND NOT a.is_grantable))))
 OR EXISTS(SELECT FROM pg_namespace n CROSS JOIN LATERAL aclexplode(n.nspacl) a WHERE a.grantee IN ('eighti_owner'::regrole,'eighti_migrator'::regrole,'eighti_runtime'::regrole) AND NOT(n.nspname='eighti' AND (a.grantee='eighti_owner'::regrole OR (a.grantee='eighti_runtime'::regrole AND a.privilege_type='USAGE' AND NOT a.is_grantable))))
 OR EXISTS(SELECT FROM pg_proc p CROSS JOIN LATERAL aclexplode(p.proacl) a WHERE a.grantee IN ('eighti_owner'::regrole,'eighti_migrator'::regrole,'eighti_runtime'::regrole))
 OR EXISTS(SELECT FROM pg_attribute a CROSS JOIN LATERAL aclexplode(a.attacl) x WHERE x.grantee IN ('eighti_owner'::regrole,'eighti_migrator'::regrole,'eighti_runtime'::regrole))
 OR EXISTS(SELECT FROM pg_type t WHERE t.typowner IN ('eighti_owner'::regrole,'eighti_migrator'::regrole,'eighti_runtime'::regrole) AND NOT(t.typowner='eighti_owner'::regrole AND t.typnamespace=to_regnamespace('eighti') AND (t.typrelid<>0 OR t.typelem<>0)))
 OR EXISTS(SELECT FROM pg_default_acl d CROSS JOIN LATERAL aclexplode(d.defaclacl) a WHERE d.defaclrole IN ('eighti_owner'::regrole,'eighti_migrator'::regrole,'eighti_runtime'::regrole) OR a.grantee IN ('eighti_owner'::regrole,'eighti_migrator'::regrole,'eighti_runtime'::regrole))
 OR EXISTS(SELECT FROM pg_database d CROSS JOIN LATERAL aclexplode(d.datacl) a WHERE a.grantee IN ('eighti_owner'::regrole,'eighti_migrator'::regrole,'eighti_runtime'::regrole)) THEN RAISE EXCEPTION 'foreign role ownership or ACL'; END IF;
 IF NOT (SELECT rolsuper FROM pg_roles WHERE oid=executor) THEN GRANT eighti_owner TO CURRENT_USER WITH ADMIN FALSE, INHERIT TRUE, SET TRUE GRANTED BY CURRENT_USER; END IF;
 IF has_database_privilege('eighti_owner',current_database(),'CREATE') THEN RAISE EXCEPTION 'unexpected product database CREATE'; END IF;
END $guard$;
SET LOCAL ROLE eighti_owner;
-- Only the installation authority supplies instance identity and its Catalog owner.
CREATE TABLE eighti.meta_instances (
 tenant text PRIMARY KEY, instance_ref text NOT NULL, service_subject text NOT NULL,
 owner_org text NOT NULL, server_ref text NOT NULL,
 UNIQUE (tenant,instance_ref)
);
CREATE TABLE eighti.meta_objects (
 tenant text NOT NULL, instance_ref text NOT NULL,
 kind text NOT NULL CHECK(kind IN ('instance','agent','grant','binding','account')),
 ref text NOT NULL, subject text, revision bigint NOT NULL DEFAULT 1,
 definition jsonb NOT NULL CHECK(jsonb_typeof(definition)='object'),
 expires_at timestamptz, revoked boolean NOT NULL DEFAULT false,
 PRIMARY KEY(tenant,instance_ref,kind,ref),
 FOREIGN KEY(tenant,instance_ref) REFERENCES eighti.meta_instances(tenant,instance_ref)
);
CREATE UNIQUE INDEX meta_agent_owner ON eighti.meta_objects(tenant,instance_ref,subject)
 WHERE kind='agent' AND NOT revoked;

GRANT SELECT ON eighti.meta_instances TO eighti_runtime;
GRANT SELECT,INSERT,UPDATE ON eighti.meta_objects TO eighti_runtime;
RESET ROLE;
REVOKE eighti_owner FROM CURRENT_USER GRANTED BY CURRENT_USER;
DO $post$
BEGIN
 IF NOT (has_table_privilege('mcp_catalog_runtime',(SELECT oid FROM pg_class WHERE relnamespace='eighti'::regnamespace AND relname='meta_instances'),'SELECT')
    AND has_table_privilege('mcp_catalog_runtime',(SELECT oid FROM pg_class WHERE relnamespace='eighti'::regnamespace AND relname='meta_objects'),'SELECT')
    AND has_table_privilege('mcp_catalog_runtime',(SELECT oid FROM pg_class WHERE relnamespace='eighti'::regnamespace AND relname='meta_objects'),'INSERT')
    AND has_table_privilege('mcp_catalog_runtime',(SELECT oid FROM pg_class WHERE relnamespace='eighti'::regnamespace AND relname='meta_objects'),'UPDATE'))
 THEN RAISE EXCEPTION 'missing runtime permissions'; END IF;
 IF has_table_privilege('mcp_catalog_runtime',(SELECT c.oid FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname='eighti' AND c.relname='meta_instances'),'INSERT,UPDATE,DELETE') OR
    pg_has_role('mcp_catalog_runtime','eighti_owner','MEMBER') OR has_schema_privilege('mcp_catalog_runtime','eighti','CREATE')
 THEN RAISE EXCEPTION 'unexpected runtime authority'; END IF;
END $post$;
COMMIT;

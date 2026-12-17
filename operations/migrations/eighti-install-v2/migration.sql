-- Customer-owned immutable projection of the reviewed workload binding.
\getenv org INSTALL_ORGANIZATION
\getenv installation INSTALL_INSTALLATION
\getenv account_uid INSTALL_ACCOUNTUID
\getenv issuer INSTALL_ISSUER
BEGIN ISOLATION LEVEL SERIALIZABLE;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '30s';
SET LOCAL search_path = pg_catalog, pg_temp;
SET LOCAL eighti.org = :'org';
SET LOCAL eighti.installation = :'installation';
SET LOCAL eighti.uid = :'account_uid';
SET LOCAL eighti.issuer = :'issuer';
DO $gate$
BEGIN
 IF current_database()<>'re8ch_billing' OR current_user NOT IN ('supabase_admin','postgres') OR pg_is_in_recovery()
 OR EXISTS (SELECT FROM pg_roles WHERE rolname='eighti_owner' AND (rolsuper OR rolcanlogin OR rolcreaterole OR rolcreatedb OR rolbypassrls OR rolreplication))
 OR (SELECT count(*) FROM pg_tables WHERE schemaname='eighti' AND tableowner='eighti_owner'
 AND tablename IN ('meta_instances','meta_objects','catalog_revisions','catalog_heads','catalog_audiences'))<>5
 -- The installer cannot resolve a schema-qualified regclass before SET ROLE.
 OR NOT EXISTS (
  SELECT FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
  WHERE n.nspname='eighti' AND c.relname='meta_instances' AND c.relkind='r'
    AND c.relowner='eighti_owner'::regrole
    AND NOT has_table_privilege('mcp_catalog_runtime',c.oid,'INSERT,UPDATE,DELETE')
 )
 THEN RAISE EXCEPTION 'installation target mismatch'; END IF;
 IF NOT (SELECT rolsuper FROM pg_roles WHERE rolname=current_user) THEN
  IF pg_has_role(current_user,'eighti_owner','SET') THEN RAISE EXCEPTION 'unexpected existing owner grant'; END IF;
  GRANT eighti_owner TO CURRENT_USER WITH ADMIN FALSE, INHERIT TRUE, SET TRUE GRANTED BY CURRENT_USER;
 END IF;
END $gate$;
SET LOCAL ROLE eighti_owner;
DO $install$
DECLARE
 org text := current_setting('eighti.org');
 inst text := current_setting('eighti.installation');
 uid text := current_setting('eighti.uid');
 issuer text := current_setting('eighti.issuer');
 principal text;
 server_id constant text := 'eighti-meta';
 tool_list constant text := $tools$@TOOLS@$tools$;
 binding text;
 revision_id text;
BEGIN
 IF org !~ '^[a-z0-9][a-z0-9.-]{0,62}$' OR inst !~ '^[a-z][a-z0-9-]{1,62}$'
 OR uid !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
 OR issuer !~ '^https://[a-z0-9][a-z0-9.-]+$' THEN RAISE EXCEPTION 'invalid installation projection'; END IF;
 principal := 'svc:'||encode(sha256(convert_to(format('["%s","%s","%s","%s"]',issuer,org,inst,uid),'UTF8')),'hex');
 -- Match the catalogPublish struct field order and its compact JSON revision hash.
 binding := format('{"class":"integration.mcp.meta","endpoint":"/v1/meta/operations","protocol":"local-openapi","bindingRef":"%s","authMode":"caller"}',inst);
 revision_id := 'rev_'||encode(sha256(convert_to(format('["%s",{"serverRef":"%s","definition":%s,"tools":%s}]',org,server_id,binding,tool_list),'UTF8')),'hex');
 PERFORM pg_advisory_xact_lock(732846103);
 IF NOT EXISTS(SELECT FROM eighti.meta_instances WHERE tenant=org) THEN
  INSERT INTO eighti.meta_instances(tenant,instance_ref,service_subject,owner_org,server_ref) VALUES(org,inst,principal,org,server_id);
  INSERT INTO eighti.meta_objects(tenant,instance_ref,kind,ref,definition) VALUES(org,inst,'instance',inst,'{"displayName":"8i"}');
  INSERT INTO eighti.catalog_revisions(owner_org,server_ref,revision_ref,definition,tools,created_by)
  VALUES(org,server_id,revision_id,binding::jsonb,tool_list::jsonb,current_user);
  INSERT INTO eighti.catalog_audiences(owner_org,server_ref,revision_ref,audience_org) VALUES(org,server_id,revision_id,org);
  INSERT INTO eighti.catalog_heads(owner_org,server_ref,revision_ref,sequence,active) VALUES(org,server_id,revision_id,2,true);
 END IF;
 IF NOT EXISTS(SELECT FROM eighti.meta_instances i JOIN eighti.catalog_heads h USING(owner_org,server_ref)
 JOIN eighti.catalog_revisions r USING(owner_org,server_ref,revision_ref)
 JOIN eighti.catalog_audiences a USING(owner_org,server_ref,revision_ref)
 JOIN eighti.meta_objects m USING(tenant,instance_ref)
 WHERE i.tenant=org AND i.instance_ref=inst AND i.service_subject=principal AND i.owner_org=org
 AND i.server_ref=server_id AND a.audience_org=org AND h.active AND h.sequence=2 AND h.revision_ref=revision_id
 AND NOT r.revoked AND r.tools=tool_list::jsonb AND r.definition=binding::jsonb
 AND m.kind='instance' AND m.ref=inst AND NOT m.revoked)
 OR EXISTS(SELECT FROM eighti.catalog_audiences WHERE owner_org=org AND server_ref=server_id AND audience_org<>org)
 THEN RAISE EXCEPTION 'conflicting or inactive installation'; END IF;
END $install$;
RESET ROLE;
REVOKE eighti_owner FROM CURRENT_USER GRANTED BY CURRENT_USER;
COMMIT;

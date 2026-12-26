BEGIN ISOLATION LEVEL SERIALIZABLE;
SET LOCAL lock_timeout='3s';
SET LOCAL statement_timeout='30s';
SELECT pg_advisory_xact_lock(732846103);
DO $$
BEGIN
 IF current_user <> 'supabase_admin' OR current_database()<>'re8ch_billing' OR pg_is_in_recovery()
    OR pg_has_role('eighti_owner','SET') OR pg_has_role('re8ch_catalog_owner','SET')
    OR has_schema_privilege('re8ch_catalog_owner','bifurcate_api','CREATE')
    OR has_schema_privilege('eighti_owner','bifurcate_api','USAGE')
    OR NOT pg_has_role('mcp_catalog_runtime','eighti_runtime','USAGE')
    OR (SELECT relowner FROM pg_class WHERE relnamespace='eighti'::regnamespace AND relname='operations')<>'eighti_owner'::regrole
    OR (SELECT proowner FROM pg_proc WHERE oid='bifurcate_api.active_openapi_operations(text)'::regprocedure)<>'re8ch_catalog_owner'::regrole
 THEN RAISE EXCEPTION 'unexpected target or privileges'; END IF;
END $$;
GRANT CREATE ON SCHEMA bifurcate_api TO re8ch_catalog_owner;
GRANT USAGE ON SCHEMA bifurcate_api TO eighti_owner;
GRANT re8ch_catalog_owner TO CURRENT_USER WITH SET TRUE;
SET LOCAL ROLE re8ch_catalog_owner;
CREATE FUNCTION bifurcate_api.eighti_read_grants()
RETURNS TABLE (tenant text, owner_org text, binding_ref text, tool_ref text, audience text, scope text, revision_ref text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog,pg_temp AS $$
 SELECT '8iops'::text, o.owner_org_ref,o.binding_ref,o.tool_ref,o.audience,o.scopes->>0,o.revision_ref
 FROM bifurcate_api.active_openapi_operations('8iops') o
 WHERE o.owner_org_ref='8iops' AND o.audience='https://eighti.service.re8ch.com' AND o.method='get'
 AND ((o.tool_ref='tool://8iops/agent-directory' AND o.path='/v1/agents' AND o.scopes='["agents.read"]'::jsonb)
 OR (o.tool_ref='tool://8iops/tool-catalog' AND o.path='/v1/catalog' AND o.scopes='["catalog.read"]'::jsonb))
$$;
REVOKE ALL ON FUNCTION bifurcate_api.eighti_read_grants() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION bifurcate_api.eighti_read_grants() TO eighti_runtime;
RESET ROLE;
GRANT re8ch_catalog_owner TO CURRENT_USER WITH SET FALSE;
REVOKE CREATE ON SCHEMA bifurcate_api FROM re8ch_catalog_owner;
GRANT eighti_owner TO CURRENT_USER WITH ADMIN FALSE, INHERIT FALSE, SET TRUE GRANTED BY CURRENT_USER;
SET LOCAL ROLE eighti_owner;
@migration@
CREATE OR REPLACE VIEW eighti.active_read_grants AS SELECT * FROM bifurcate_api.eighti_read_grants();
GRANT SELECT ON eighti.active_read_grants TO eighti_runtime;
GRANT INSERT ON eighti.delegated_read_usage TO eighti_runtime;
RESET ROLE;
REVOKE eighti_owner FROM CURRENT_USER GRANTED BY CURRENT_USER;
REVOKE USAGE ON SCHEMA bifurcate_api FROM eighti_owner;
DO $$
BEGIN
 IF pg_has_role('eighti_owner','SET') OR pg_has_role('re8ch_catalog_owner','SET')
 OR has_table_privilege('mcp_catalog_runtime',(SELECT oid FROM pg_class WHERE relnamespace='eighti'::regnamespace AND relname='delegated_read_usage'),'SELECT,UPDATE,DELETE,TRUNCATE')
 OR NOT has_table_privilege('mcp_catalog_runtime',(SELECT oid FROM pg_class WHERE relnamespace='eighti'::regnamespace AND relname='delegated_read_usage'),'INSERT')
 OR NOT has_table_privilege('mcp_catalog_runtime',(SELECT oid FROM pg_class WHERE relnamespace='eighti'::regnamespace AND relname='active_read_grants'),'SELECT')
 THEN RAISE EXCEPTION 'privileges differ'; END IF;
END $$;
COMMIT;

BEGIN;
SET LOCAL lock_timeout='3s';
SET LOCAL statement_timeout='15s';
DO $$
BEGIN
 IF current_database()<>'re8ch_billing' OR current_user<>'supabase_admin' OR pg_is_in_recovery()
    OR NOT EXISTS (
      SELECT FROM pg_proc WHERE oid='bifurcate_api.active_openapi_operations(text)'::regprocedure
      AND proowner='re8ch_catalog_owner'::regrole AND prosecdef
      AND proconfig=ARRAY['search_path=pg_catalog, pg_temp']
      AND encode(sha256(convert_to(prosrc,'UTF8')),'hex')='@SOURCE@')
    OR NOT has_schema_privilege('mcp_catalog_runtime','bifurcate_api','USAGE')
    OR NOT has_table_privilege('mcp_catalog_runtime','bifurcate.active_mcp_catalog','SELECT')
    OR NOT has_function_privilege(current_user,'bifurcate_api.active_openapi_operations(text)','EXECUTE WITH GRANT OPTION')
 THEN RAISE EXCEPTION 'unexpected Catalog authority or projection'; END IF;
END $$;
GRANT EXECUTE ON FUNCTION bifurcate_api.active_openapi_operations(text) TO mcp_catalog_runtime;
DO $$ BEGIN
 IF NOT has_function_privilege('mcp_catalog_runtime','bifurcate_api.active_openapi_operations(text)','EXECUTE')
    OR has_function_privilege('mcp_catalog_runtime','bifurcate_api.active_openapi_operations(text)','EXECUTE WITH GRANT OPTION')
 THEN RAISE EXCEPTION 'Catalog runtime grant mismatch'; END IF;
END $$;
COMMIT;

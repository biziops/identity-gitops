\set ON_ERROR_STOP on
\set VERBOSITY terse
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
    OR to_regclass('eighti.inbox_messages') IS NULL
 THEN RAISE EXCEPTION 'unexpected supplier or inbox'; END IF;
END $$;
GRANT eighti_owner TO CURRENT_USER WITH ADMIN FALSE, INHERIT FALSE, SET TRUE GRANTED BY CURRENT_USER;
SET LOCAL ROLE eighti_owner;
@migration@
SELECT hive_source, hive_protocol FROM eighti.inbox_messages LIMIT 0;
RESET ROLE;
REVOKE eighti_owner FROM CURRENT_USER GRANTED BY CURRENT_USER;
DO $$
BEGIN
 IF pg_has_role('eighti_owner','SET') THEN RAISE EXCEPTION 'residual owner access'; END IF;
END $$;
COMMIT;

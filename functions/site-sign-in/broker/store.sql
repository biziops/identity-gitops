CREATE TABLE IF NOT EXISTS oidc_objects (
 kind text NOT NULL, id text NOT NULL, payload jsonb NOT NULL,
 expires_at timestamptz NOT NULL, PRIMARY KEY(kind,id)
);
REVOKE ALL ON oidc_objects FROM PUBLIC;
CREATE INDEX IF NOT EXISTS oidc_grants ON oidc_objects ((payload->>'grantId'));
CREATE INDEX IF NOT EXISTS oidc_expiry ON oidc_objects (expires_at);
CREATE INDEX IF NOT EXISTS oidc_uid ON oidc_objects ((payload->>'uid'));

-- Only install the resolver when the shared registry lives in this database.
-- Reapply after installing the registry, before enabling the Firebase path.
DO $install$ BEGIN
 IF to_regclass('identity_registry.subjects') IS NOT NULL THEN
  EXECUTE $sql$
    CREATE OR REPLACE FUNCTION identity_registry.primary_subject(gid uuid, provider text)
    RETURNS text LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog,pg_temp
    AS 'SELECT subject FROM identity_registry.subjects WHERE global_id=gid AND issuer=provider'
  $sql$;
  REVOKE ALL ON FUNCTION identity_registry.primary_subject(uuid,text) FROM PUBLIC;
 END IF;
END $install$;

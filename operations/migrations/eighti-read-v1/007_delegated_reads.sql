BEGIN;
-- Installation authority owns this view. Fail closed until a reviewed live source replaces it.
CREATE VIEW eighti.active_read_grants AS
SELECT NULL::text AS tenant, NULL::text AS owner_org, NULL::text AS binding_ref,
       NULL::text AS tool_ref, NULL::text AS audience, NULL::text AS scope,
       NULL::text AS revision_ref WHERE false;
CREATE TABLE eighti.delegated_read_usage (
 operation_id text PRIMARY KEY REFERENCES eighti.operations(operation_id),
 issuer text NOT NULL, request_id uuid NOT NULL, tenant text NOT NULL,
 owner_org text NOT NULL, binding_ref text NOT NULL, revision_ref text NOT NULL,
 service_ref text NOT NULL CHECK(service_ref IN ('8iops/agent-runtime.v1','8iops/tool-catalog.v1')),
 meter_code text NOT NULL DEFAULT 'successful_calls' CHECK(meter_code='successful_calls'),
 quantity integer NOT NULL DEFAULT 1 CHECK(quantity=1),
 observed_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 UNIQUE(issuer,request_id)
);
COMMIT;

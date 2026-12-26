# 8i Agent self-management

Use a reviewed immutable checkout of 8iops/agent-gitops. Run from this directory.

```sh
python3 revision.py < "$EIGHTI/runtime/8i/openapi.json" > "$REVIEW_DIR/eighti-provider.json"
```

Review the resulting provider definition before publication. Catalog computes
the SHA-256 of PostgreSQL jsonb text. Do not hash the Python output bytes.
The provider must verify the invocation JWT, active tenant and caller binding
and recheck plan ownership and self target on apply. A schema cannot enforce
plan ownership. Refuse activation until cross-tenant and foreign-plan denials
and an actual caller-scoped describe have been verified.

Use the supplier's Catalog installation receipt for the service instance.
Resolve exactly one ready binding in Billing with the following read-only query.
Missing or duplicate results block publication. Never fabricate identifiers.

```sql
select b.binding_ref, b.service_binding_ref
from bifurcate.ready_tool_bindings b
join bifurcate.tool_revisions r using (revision_ref)
where b.active_org_ref = :'tenant' and b.owner_org_ref = :'supplier'
  and b.service_instance_ref = :'instance' and b.provider_kind = 'openapi'
  and b.tool_ref = 'tool://8iops/agent-meta'
  and b.provider_audience = 'https://eighti.service.re8ch.com'
  and b.allowed_scopes = '["agents.self.manage"]'::jsonb
  and r.definition_sha256 = :'reviewed_digest';
```

Use catalog-provider-v1 under the supplier migration role. The ready binding
is binding_ref. The independently verified resolver is service_binding_ref.
Pin upstreamRevision to sha256 plus a colon and the reviewed digest.
Submit oas_eighti_agent_meta with the exact inline request schema from
paths["/v1/meta/operations"].post.requestBody.content["application/json"].schema
under openapi. Follow catalog-public-v1 through independent approval and activation.
Verify tools/list and tools/call with {"phase":"describe","target":"self"}.
Withdraw and verify cached denial before disabling a binding.

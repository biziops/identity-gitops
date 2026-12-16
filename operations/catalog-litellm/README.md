# LiteLLM provider revision

Run from this directory with the approved HTTPS service origin in AUDIENCE.

```sh
curl -fsS "$AUDIENCE/openapi.json" | python3 revision.py "$AUDIENCE"
```

Review the output as the provider definition for catalog-openapi-v1. Compute its digest with the Catalog PostgreSQL jsonb canonicalization. Use the resulting sha256 revision for oas_model_list_v1_models_get with an empty object input schema and additionalProperties false.

Keep the binding disabled until the supplier validates service ownership and maps the existing OAuth reference to a caller-scoped LiteLLM key resolver. Never forward a login credential or a master key. Require delegated success and cross-tenant denial before activation. Publication and independent approval stay with Commerce Catalog.

# Scoped OpenAPI publication

Run from the repository root against an immutable supplier document. Select the
audience, tool reference and allowed scopes from the reviewed installation.
Repeat the scope flag for additional approved scopes.

```sh
python3 operations/catalog-openapi/revision.py \
  --tool-ref "$TOOL_REF" --audience "$AUDIENCE" --scope "$SCOPE" \
  < "$OPENAPI_JSON" > "$REVISION_INPUT"
```

Use the provider object as the supplier revision definition and the tools
array as the source of names and input schemas for the Commerce submission.
Compute digests in PostgreSQL using the existing JSONB functions. Preserve
all existing ownership, resolver and approval checks in
[prebinding](../migrations/catalog-provider-v1/README.md) and
[publication](../migrations/catalog-openapi-v1/README.md).

The input is a scoped OpenAPI 3.1 service document with a single matching
server, an HTTP bearer security scheme and explicit operation scopes.
The runtime supports fixed paths for parameterless GET and JSON object POST.
Reject the entire revision on incompatible operations. The supplier must
validate invocation tokens and enforce active organization and binding.
Verify discovery, a real delegated call, and withdrawal after activation.

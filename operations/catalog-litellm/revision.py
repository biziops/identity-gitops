"""Render the fixed provider revision for supplier review, without publishing."""
import json
import sys
import re

PATH = "/v1/models"
OP = "model_list_v1_models_get"
SCOPE = "litellm.models.read"
AUTH = {"type": "apiKey", "in": "header", "name": "x-litellm-api-key"}
PARAMS = {"return_wildcard_routes", "team_id", "include_model_access_groups",
          "only_model_access_groups", "include_metadata", "fallback_type",
          "scope", "healthy_only"}


def revision(source, audience):
    if not re.fullmatch(r"https://[a-z0-9][a-z0-9-]*\.service\.re8ch\.com", audience):
        raise ValueError("invalid service audience")
    item = source["paths"][PATH]
    op = item["get"]
    params = op["parameters"]
    if (source["openapi"] != "3.1.0"
            or source.get("servers", [{"url": audience}]) != [{"url": audience}]
            or {"servers", "$ref", "parameters"} & item.keys()
            or {"servers", "$ref", "requestBody"} & op.keys()
            or {k: v for k, v in source["components"]["securitySchemes"]["APIKeyHeader"].items() if k != "description"} != AUTH
            or op["operationId"] != OP or "200" not in op["responses"]
            or op["security"] != [{"APIKeyHeader": []}]
            or len(params) != len(PARAMS) or {p["name"] for p in params} != PARAMS
            or any(p.get("required", False) is not False or p["in"] != "query" or "$ref" in p for p in params)):
        raise ValueError("unexpected model discovery contract")
    # No caller-selected team, scope, metadata or wildcard options.
    fixed = {"operationId": OP, "summary": "List models available to this caller",
             "x-re8ch-scopes": [SCOPE], "security": [{"APIKeyHeader": []}],
             "responses": {"200": {"description": "Authorized model list"}}}
    return {"toolRef": "tool://litellm/models", "providerAudience": audience,
            "allowedScopes": [SCOPE],
            "openapi": {"openapi": "3.1.0", "servers": [{"url": audience}],
                        "info": {"title": "LiteLLM model discovery", "version": "1"},
                        "components": {"securitySchemes": {"APIKeyHeader": AUTH}},
                        "paths": {PATH: {"get": fixed}}}}


if __name__ == "__main__":
    print(json.dumps(revision(json.load(sys.stdin), sys.argv[1]), sort_keys=True))

"""Compile scoped supplier OpenAPI into existing Billing revision and tool inputs."""
import argparse
import json
import re
import sys

from jsonschema import Draft202012Validator


def check(condition, message):
    if not condition:
        raise ValueError(message)


def unique(items):
    obj = dict(items)
    check(len(obj) == len(items), "duplicate JSON key")
    return obj


def inline(value):
    if isinstance(value, dict):
        check(not {"$ref", "$dynamicRef", "$recursiveRef"}.intersection(value), "inline schema required")
        for child in value.values():
            inline(child)
    elif isinstance(value, list):
        for child in value:
            inline(child)


def compile_revision(doc, tool, audience, scopes):
    check(re.fullmatch(r"tool://[a-z0-9_-]+/[a-z0-9._-]+", tool), "invalid tool reference")
    check(re.fullmatch(r"https://(?:api|[a-z0-9][a-z0-9-]*\.service)\.re8ch\.com", audience),
          "unsupported audience")
    check(re.fullmatch(r"3\.1\.\d+", doc["openapi"]), "OpenAPI 3.1 required")
    check(doc["servers"] == [{"url": audience}], "audience mismatch")
    schemes = doc["components"]["securitySchemes"]
    tools, used = {}, set()
    for path, item in doc["paths"].items():
        check(re.fullmatch(r"(?:/[a-zA-Z0-9_-]+)+", path), "fixed path required")
        check(item and set(item) <= {"get", "post"}, f"unsupported path item {path}")
        for method, op in item.items():
            name = op["operationId"]
            check(re.fullmatch("[a-z][a-z0-9_]{0,58}", name) and name not in tools,
                  f"invalid or duplicate operationId {name}")
            check(not {"servers", "parameters", "$ref", "callbacks"}.intersection(op), name)
            security = op.get("security", doc.get("security"))
            check(isinstance(security, list) and len(security) == 1 and
                  isinstance(security[0], dict) and len(security[0]) == 1, f"{name}: bearer required")
            scheme, requirements = next(iter(security[0].items()))
            auth = schemes[scheme]
            check(requirements == [] and auth["type"] == "http" and auth["scheme"] == "bearer",
                  f"{name}: unsupported security")
            required = op["x-re8ch-scopes"]
            check(isinstance(required, list) and 1 <= len(required) <= 16 and
                  all(re.fullmatch("[a-z][a-z0-9:._/-]{0,127}", s) for s in required)
                  and set(required) <= set(scopes), f"{name}: unapproved scope")
            used.update(required)
            if method == "get":
                check("requestBody" not in op, "GET must have no body")
                schema = {"type": "object", "additionalProperties": False}
            else:
                body = op["requestBody"]
                check(set(body["content"]) == {"application/json"} and "$ref" not in body, name)
                schema = body["content"]["application/json"]["schema"]
                check(schema["type"] == "object", name)
                inline(schema)
                Draft202012Validator.check_schema(schema)
            tools[name] = {"name": "oas_" + name, "inputSchema": schema,
                           "description": op.get("summary", name)}
    check(tools and used == set(scopes), "empty revision or surplus scopes")
    return {"provider": {"toolRef": tool, "providerAudience": audience,
                         "allowedScopes": sorted(used), "openapi": doc},
            "tools": [tools[key] for key in sorted(tools)]}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--tool-ref", required=True)
    parser.add_argument("--audience", required=True)
    parser.add_argument("--scope", action="append", required=True)
    args = parser.parse_args()
    try:
        data = compile_revision(json.load(sys.stdin, object_pairs_hook=unique),
                                args.tool_ref, args.audience, args.scope)
        print(json.dumps(data, sort_keys=True, allow_nan=False))
    except (KeyError, TypeError, ValueError) as exc:
        parser.error(str(exc))

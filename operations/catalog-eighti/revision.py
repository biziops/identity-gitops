"""Build a review candidate from the supplier's pinned runtime/8i/openapi.json."""
import json
import sys

ORIGIN = "https://eighti.service.re8ch.com"
PATH = "/v1/meta/operations"
SCOPE = "agents.self.manage"
OP = "eighti_agent_meta"


def revision(source):
    schemas = source["components"]["schemas"]
    item = source["paths"][PATH]
    post = item["post"]
    phases = ("Describe", "Plan", "Apply")
    expected = [{"$ref": "#/components/schemas/" + phase} for phase in phases]
    if (not source["openapi"].startswith("3.1.")
            or post["operationId"] != "operateMeta"
            or any({"parameters", "servers", "$ref"} & node.keys() for node in (item, post))
            or post["requestBody"]["content"]["application/json"]["schema"] != {"oneOf": expected}
            or post["requestBody"]["required"] is not True or "200" not in post["responses"]):
        raise ValueError("unexpected 8i operation")

    def inline(value, seen=()):
        if isinstance(value, list):
            return [inline(v, seen) for v in value]
        if not isinstance(value, dict):
            return value
        if "$ref" not in value:
            return {k: inline(v, seen) for k, v in value.items()}
        ref = value["$ref"]
        name = ref.split("/")[-1]
        if len(value) != 1 or ref != "#/components/schemas/" + name or name in seen:
            raise ValueError("unsupported schema reference")
        return inline(schemas[name], seen + (name,))

    branches = []
    for phase in phases:
        branch = schemas[phase]
        if phase == "Plan":
            fields = branch["properties"]
            define = {"$ref": "#/components/schemas/Define"}
            if (define not in fields["arguments"]["anyOf"]
                    or not {"operation", "arguments"} <= set(branch["required"])
                    or fields["operation"] != {"$ref": "#/components/schemas/MetaOperation"}):
                raise ValueError("unexpected plan contract")
            branch = {**branch, "properties": {**fields, "arguments": define}}
        schema = inline(branch)
        props = schema["properties"]
        if (schema["type"] != "object" or schema["additionalProperties"] is not False
                or props["phase"] != {"const": phase.lower()} or "phase" not in schema["required"]):
            raise ValueError("unexpected phase")
        if phase != "Apply":
            if "target" not in schema["required"] or {"const": "self"} not in props["target"]["oneOf"]:
                raise ValueError("missing self target")
            props["target"] = {"const": "self"}
        elif set(props) != {"phase", "planHash", "idempotencyKey", "approvalRef"} or set(schema["required"]) != set(props) - {"approvalRef"}:
            raise ValueError("unexpected apply shape")
        if phase == "Plan":
            operation = props["operation"]
            arguments = props["arguments"]
            if ("toolName" not in operation["required"]
                    or operation["additionalProperties"] is not False
                    or arguments["additionalProperties"] is not False
                    or set(arguments["properties"]) != {"displayName", "instructionRef", "modelRef", "bindingRefs"}):
                raise ValueError("unexpected self definition")
            operation["properties"]["toolName"]["const"] = "definition.update"
        branches.append(schema)

    op = {"operationId": OP, "summary": "Describe, plan or apply changes to the calling Agent",
          "x-re8ch-scopes": [SCOPE], "security": [{"invocation": []}],
          "requestBody": {"required": True, "content": {"application/json": {
              "schema": {"type": "object", "oneOf": branches}}}},
          "responses": {"200": {"description": "Description, plan or receipt"}}}
    return {"toolRef": "tool://8iops/agent-meta", "providerAudience": ORIGIN,
            "allowedScopes": [SCOPE], "openapi": {
                "openapi": "3.1.0", "info": {"title": "8i Agent self-management", "version": "1"},
                "servers": [{"url": ORIGIN}], "paths": {PATH: {"post": op}},
                "components": {"securitySchemes": {"invocation": {
                    "type": "http", "scheme": "bearer", "bearerFormat": "JWT"}}}}}


if __name__ == "__main__":
    print(json.dumps(revision(json.load(sys.stdin)), sort_keys=True))

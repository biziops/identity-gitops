import unittest

from pathlib import Path
from runpy import run_path

_eighti = run_path(str(Path(__file__).with_name("revision.py")))
PATH = _eighti["PATH"]
revision = _eighti["revision"]


def contract():
    schemas = {"Target": {"oneOf": [{"const": "self"}, {"type": "object"}]}}
    schemas["MetaOperation"] = {"required": ["toolName"], "additionalProperties": False,
                                "properties": {"toolName": {"type": "string"}}}
    schemas["Define"] = {"additionalProperties": False, "properties": {
        key: {} for key in ("displayName", "instructionRef", "modelRef", "bindingRefs")}}
    schemas["Grant"] = {"properties": {"lifetime": {}}}
    refs = []
    for name in ("Describe", "Plan", "Apply"):
        props = {"phase": {"const": name.lower()}}
        if name == "Apply":
            props.update(planHash={}, idempotencyKey={}, approvalRef={})
        else:
            props["target"] = {"$ref": "#/components/schemas/Target"}
        if name == "Plan":
            props["operation"] = {"$ref": "#/components/schemas/MetaOperation"}
            props["arguments"] = {"anyOf": [{"$ref": "#/components/schemas/" + ref}
                                            for ref in ("Define", "Grant")]}
        schemas[name] = {"type": "object", "additionalProperties": False,
                         "properties": props, "required": sorted(set(props) - {"approvalRef"})}
        refs.append({"$ref": "#/components/schemas/" + name})
    post = {"operationId": "operateMeta", "responses": {"200": {}},
            "requestBody": {"required": True, "content": {
                "application/json": {"schema": {"oneOf": refs}}}}}
    return {"openapi": "3.1.0", "paths": {PATH: {"post": post}}, "components": {"schemas": schemas}}


class RevisionTest(unittest.TestCase):
    def test_projection(self):
        op = revision(contract())["openapi"]["paths"][PATH]["post"]
        self.assertEqual(op["operationId"], "eighti_agent_meta")
        branches = op["requestBody"]["content"]["application/json"]["schema"]["oneOf"]
        for schema in branches[:2]:
            self.assertEqual(schema["properties"]["target"], {"const": "self"})
        self.assertNotIn("target", branches[2]["properties"])

    def test_definition_only(self):
        source = contract()
        before = revision(source)
        source["components"]["schemas"]["Grant"]["properties"].clear()
        self.assertEqual(before, revision(source))
        body = before["openapi"]["paths"][PATH]["post"]["requestBody"]
        plan = body["content"]["application/json"]["schema"]["oneOf"][1]["properties"]
        self.assertEqual(plan["operation"]["properties"]["toolName"]["const"], "definition.update")
        self.assertEqual(plan["arguments"], source["components"]["schemas"]["Define"])
        source["components"]["schemas"]["Define"]["properties"]["grant"] = {}
        with self.assertRaises(ValueError):
            revision(source)

    def test_rejects_drift(self):
        for name in ("servers", "parameters", "$ref"):
            source = contract()
            source["paths"][PATH]["post"][name] = []
            with self.assertRaises(ValueError):
                revision(source)
        source = contract()
        source["components"]["schemas"]["Apply"]["properties"]["target"] = {}
        with self.assertRaises(ValueError):
            revision(source)

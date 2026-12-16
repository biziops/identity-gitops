import unittest

from revision import PATH, revision


def contract():
    schemas = {"Target": {"oneOf": [{"const": "self"}, {"type": "object"}]}}
    refs = []
    for name in ("Describe", "Plan", "Apply"):
        props = {"phase": {"const": name.lower()}}
        if name == "Apply":
            props.update(planHash={}, idempotencyKey={}, approvalRef={})
        else:
            props["target"] = {"$ref": "#/components/schemas/Target"}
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

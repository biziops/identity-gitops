import unittest
from revision import AUTH, OP, PARAMS, PATH, revision


class Revision(unittest.TestCase):
    audience = "https://demo.service.re8ch.com"

    def setUp(self):
        self.op = {"operationId": OP, "responses": {"200": {}},
                   "security": [{"APIKeyHeader": []}],
                   "parameters": [{"name": k, "in": "query"} for k in PARAMS]}
        self.source = {"openapi": "3.1.0", "paths": {PATH: {"get": self.op}, "/key/new": {}},
                       "components": {"securitySchemes": {"APIKeyHeader": AUTH.copy()}}}

    def test_fixed(self):
        out = revision(self.source, self.audience)["openapi"]
        self.assertEqual(list(out["paths"]), [PATH])
        self.assertNotIn("parameters", out["paths"][PATH]["get"])
        self.assertEqual(out["servers"], [{"url": self.audience}])

    def test_drift(self):
        for change in ({"servers": []}, {"requestBody": {}}, {"security": []},
                       {"operationId": "write"}, {"parameters": []}):
            with self.subTest(change=change), self.assertRaises(ValueError):
                revision({**self.source, "paths": {PATH: {"get": self.op | change}}}, self.audience)

    def test_required(self):
        self.op["parameters"][0]["required"] = True
        with self.assertRaises(ValueError):
            revision(self.source, self.audience)

    def test_wrong_host(self):
        with self.assertRaises(ValueError):
            revision(self.source, self.audience + "/other")

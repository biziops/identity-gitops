"""Public API contracts must describe products, not synthetic-only inputs."""
import hashlib
from pathlib import Path
import unittest

from jsonschema import Draft4Validator
import yaml

ROOT = Path(__file__).resolve().parents[2]
RAW = (Path(__file__).parent / "openapi.yaml").read_bytes()
DOC = yaml.safe_load(RAW)


def validator(schema):
    return Draft4Validator({"allOf": [schema], "components": DOC["components"]})


def request_schema(path):
    return DOC["paths"][path]["post"]["requestBody"]["content"]["application/json"]["schema"]


class MarketplaceContractTest(unittest.TestCase):
    def test_product_service_payloads_and_database_enums(self):
        create = DOC["components"]["schemas"]["ServiceCreate"]
        update = DOC["components"]["schemas"]["ServiceUpdate"]
        sql = (ROOT / "sql/055_billing_marketplace_omni_ledger.sql").read_text()
        for key in ("pricing_mode", "lifecycle"):
            values = update["properties"][key]["enum"]
            self.assertIn("(" + ",".join("'" + v + "'" for v in values) + ")", sql)
        body = {"owner_tenant_ref": "example-tenant", "service_ref": "example/software",
                "name": "Example", "description": "x" * 1500, "endpoint_ref": "service:example",
                "pricing_mode": "fixed_and_metered"}
        validator(create).validate(body)
        self.assertFalse(validator(create).is_valid({**body, "pricing_mode": "hybrid"}))
        body.pop("owner_tenant_ref")
        for state in ("published", "paused", "retired"):
            validator(update).validate({**body, "lifecycle": state})
        self.assertFalse(validator(update).is_valid({**body, "lifecycle": "active"}))

    def test_personal_and_organization_wallets(self):
        v = validator(request_schema("/v1/credits/wallets"))
        v.validate({"owner_kind": "personal"})
        v.validate({"owner_kind": "organization", "tenant_ref": "example-tenant"})
        self.assertFalse(v.is_valid({"owner_kind": "organization"}))
        self.assertFalse(v.is_valid({"owner_kind": "personal", "tenant_ref": "other"}))

    def test_fixed_metered_and_combined_price_payloads(self):
        v = validator(request_schema("/v1/credits/service-prices"))
        base = {"service_ref": "example/software", "source_ref": "config-v1"}
        component = {"meter_code": "request", "display_unit": "request",
                     "bundle_quantity": "1", "amount_minor": 10}
        v.validate({**base, "fixed_amount_minor": 10, "components": []})
        v.validate({**base, "components": [component]})
        v.validate({**base, "fixed_amount_minor": 10, "components": [component]})
        v.validate({**base, "components": [{**component, "bundle_quantity": 0.5}]})
        self.assertFalse(v.is_valid(base))
        self.assertFalse(v.is_valid({**base, "components": []}))
        self.assertFalse(v.is_valid({**base, "components": [{**component, "bundle_quantity": "0"}]}))

    def test_real_payment_contract_does_not_authorize_provider_tests(self):
        v = validator(request_schema("/v1/payments"))
        base = {"business_reference": "purchase-001", "amount_minor": 100}
        for provider in ("stripe", "wechatpay", "alipay", "paypal"):
            v.validate({**base, "connector": provider})
        self.assertFalse(v.is_valid({**base, "connector": "credits"}))
        manifest = yaml.safe_load((ROOT / ".re8ch/api-conformance.yaml").read_text())
        payment = next(t for t in manifest["targets"] if t["name"] == "payment-credits")
        self.assertNotIn("createPayment", payment["mutationOperationIds"])
        self.assertTrue(payment["forbidsProviderCharges"])
        self.assertEqual(payment["schemaSha256"], hashlib.sha256(RAW).hexdigest())


if __name__ == "__main__":
    unittest.main()

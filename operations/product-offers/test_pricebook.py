import json
import re
import unittest
from pathlib import Path
from unittest.mock import Mock

from pricebook import load_prices
from register import PLANS, PRODUCTS

ROOT = Path(__file__).resolve().parents[2]


class Prices(unittest.TestCase):
    def test_wallet_terms(self):
        sql = (ROOT / "sql/143_product_wallet.sql").read_text()
        block = sql.split("insert into payment.product_plans values")[1].split(";")[0]
        expected = re.findall(r"\('([^']+)','([^']+)','([^']+)','([^']+)',(\d+)\)", block)
        actual = []
        for key in PRODUCTS:
            p = PLANS[key]
            actual.append((key, p["service"], p["seller"], p["meter"], str(p["bundle"])))
            self.assertEqual(p["usd_minor"], 1)
            self.assertIn(f"check(amount_minor={p['checkout_usd_minor']})", sql)
            ledger = p["meter"] == "instance_runtime"
            self.assertEqual(p["unit"], "second" if ledger else "call")
            tariff = (ROOT / ("sql/066_billing_ledger_service.sql" if ledger else
                              "operations/migrations/eighti-services-v1/tariff.sql")).read_text()
            self.assertIn("'" + p["service"] + "'", tariff)
            display = "instance-hour" if ledger else "call"
            self.assertIn(f"'{p['meter']}','{display}',{p['bundle']},{p['cny_catalog_minor']}", tariff)
        self.assertCountEqual(actual, expected)

    def test_siren_terms(self):
        orders = (ROOT / "sql/141_siren_self_checkout.sql").read_text()
        periods = (ROOT / "sql/136_siren_periods.sql").read_text()
        keys = set(PLANS) - set(PRODUCTS)
        self.assertEqual(keys, {"siren-monthly-v1", "siren-usage-v1"})
        for key in keys:
            p = PLANS[key]
            self.assertIn(f"plan='{key}' and amount_minor={p['checkout_usd_minor']}", orders)
            self.assertEqual(p["checkout"], "monthly" if key == "siren-monthly-v1" else "prepaid")
            self.assertEqual((p["seller"], p["meter"], p["unit"], p["bundle"]),
                             ("siren-observer", "successful_requests", "request", 1))
            self.assertIn(f"then {PLANS['siren-monthly-v1']['included']} else "
                          f"{PLANS['siren-usage-v1']['included']} end,{p['usd_minor']},"
                          f"{p['usage_cap_usd_minor']},p_start", periods)

    def test_invalid_entries(self):
        a, b = list(PLANS.values())[:2]
        for rows in ([a, a], [dict(a, bundle=True)], [dict(a, usd_minor=0)],
                     [dict(a, checkout_usd_minor=5.0)], [a, dict(b, stripe_price=a["stripe_price"])]):
            path = Mock()
            path.read_text.return_value = json.dumps(rows)
            with self.assertRaises(ValueError):
                load_prices(path)


class Platform(unittest.TestCase):
    def test_baseline(self):
        import csv
        sql = (ROOT / "sql/055_billing_marketplace_omni_ledger.sql").read_text()
        block = sql.split("for v in select * from (values")[-1].split("loop")[0]
        entries = re.findall(r"\('(platform/[^']+)','([^']+)','([^']+)',(\d+)(?:::numeric)?\)", block)
        self.assertIn("v.bundle_quantity,10)", sql)
        with Path(__file__).with_name("platform.csv").open() as f:
            rows = list(csv.reader(f))[1:]
        self.assertTrue(entries)
        self.assertCountEqual(rows, [[*r, "10"] for r in entries])

    def test_review(self):
        from reconcile import compare
        row = dict(service_ref="platform/storage.bucket.v1", meter_code="object_request",
                   currency="CNY", pricing_mode="metered", display_unit="10,000 requests",
                   amount_minor="10", bundle_quantity="10000.000", price_status="ok")
        for changes, status in [({}, "missing_from_export"), ({"currency": "USD"}, "changed"),
                                ({"bundle_quantity": "1"}, "changed"), ({"amount_minor": "1"}, "changed"),
                                ({"meter_code": "unknown"}, "untracked")]:
            self.assertEqual(next(compare([dict(row, **changes)]))[2], status)

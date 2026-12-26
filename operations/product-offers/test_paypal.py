import unittest
from pathlib import Path
from runpy import run_path
from urllib.parse import parse_qs, urlsplit
from uuid import UUID

ensure_product = run_path(str(Path(__file__).with_name("paypal.py")))["ensure_product"]
PRODUCTS = "/v1/catalogs/products"
SKU = "RE8CH-PILLARS-CLOUD"
TITLE = "Pillars Cloud"
PRODUCT = {"id": SKU, "name": TITLE, "type": "SERVICE"}


class Catalog:
    def __init__(self, rows=()):
        self.rows = list(rows)
        self.writes = []
        self.pages = []
        self.timeout = False

    def __call__(self, method, path, body=None, request_id=None):
        if method == "GET" and path.startswith(PRODUCTS + "?"):
            query = parse_qs(urlsplit(path).query)
            assert query["page_size"] == ["20"] and query["total_required"] == ["true"]
            page = int(query["page"][0])
            self.pages.append(page)
            return {"products": self.rows[20*(page-1):20*page], "total_items": len(self.rows),
                    "total_pages": (len(self.rows) + 19) // 20}
        if method == "GET" and path.startswith(PRODUCTS + "/"):
            return next((x for x in self.rows if x["id"] == path.split("/")[-1]), None)
        if method == "POST" and path == PRODUCTS:
            self.writes.append((body, request_id))
            self.rows.append(body.copy())
            if self.timeout:
                raise TimeoutError
            return {"id": body["id"]}
        raise AssertionError((method, path))


class ProductTest(unittest.TestCase):
    def test_preview(self):
        request = Catalog()
        self.assertEqual(ensure_product(request, "pillars-cloud", TITLE),
                         {"id": SKU, "state": "missing"})
        self.assertEqual(request.writes, [])

    def test_create_and_reconcile(self):
        request = Catalog()
        for state in ["created", "existing"]:
            self.assertEqual(ensure_product(request, "pillars-cloud", TITLE, True),
                             {"id": SKU, "state": state})
        self.assertEqual(len(request.writes), 1)
        body, request_id = request.writes[0]
        self.assertEqual(body, PRODUCT)
        self.assertEqual(UUID(request_id).version, 5)
        second = Catalog()
        ensure_product(second, "pillars-cloud", TITLE, True)
        self.assertEqual(second.writes, request.writes)

    def test_timeout_after_commit(self):
        request = Catalog()
        request.timeout = True
        with self.assertRaises(TimeoutError):
            ensure_product(request, "pillars-cloud", TITLE, True)
        self.assertEqual(ensure_product(request, "pillars-cloud", TITLE, True)["state"], "existing")
        self.assertEqual(len(request.writes), 1)

    def test_conflict_on_later_page_even_for_existing_id(self):
        for first in [PRODUCT, {"id": "other-1", "name": "Other"}]:
            request = Catalog([first] + [{"id": f"other-{n}", "name": f"Other {n}"}
                                         for n in range(2, 21)] +
                              [{"id": "PROD-OTHER", "name": " PILLARS  cloud "}])
            with self.assertRaisesRegex(RuntimeError, "another ID"):
                ensure_product(request, "pillars-cloud", TITLE, True)
            self.assertEqual(request.pages, [1, 2])
            self.assertFalse(request.writes)

    def test_drift_stops_without_updating(self):
        for row in [dict(PRODUCT, type="PHYSICAL"), dict(PRODUCT, name="Renamed")]:
            request = Catalog([row])
            with self.assertRaises(RuntimeError):
                ensure_product(request, "pillars-cloud", TITLE, True)
            self.assertFalse(request.writes)

    def test_incomplete_catalog_fails_closed(self):
        for result in [None, {}, {"products": [], "total_items": 1, "total_pages": 1},
                       {"products": [PRODUCT, PRODUCT], "total_items": 2, "total_pages": 1}]:
            def request(method, path):
                self.assertEqual(method, "GET")
                return result
            with self.assertRaises(RuntimeError):
                ensure_product(request, "pillars-cloud", TITLE, True)

    def test_missing_readback_and_wrong_created_id(self):
        for created in [None, {"id": "other"}, {"id": SKU}]:
            def request(method, path, **kwargs):
                if method == "POST":
                    return created
                if "?" in path:
                    return {"total_items": 0, "total_pages": 0}
                return None
            with self.assertRaises(RuntimeError):
                ensure_product(request, "pillars-cloud", TITLE, True)

    def test_strict_inputs(self):
        for key, title, apply in [("../item", TITLE, True), ("A", TITLE, True),
                                  ("a--b", TITLE, True), ("abc", " ", True),
                                  ("abc", "a"*128, True), ("abc", TITLE, "false")]:
            with self.assertRaises(ValueError):
                ensure_product(None, key, title, apply)

    def test_long_and_short_skus(self):
        ids = [ensure_product(Catalog(), key, TITLE)["id"]
               for key in ("8i", "a"*60+"x", "a"*60+"y")]
        self.assertEqual(len(set(ids)), 3)
        self.assertTrue(all(6 <= len(sku) <= 50 for sku in ids))


if __name__ == "__main__":
    unittest.main()

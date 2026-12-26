import unittest
from unittest.mock import patch
import register


class Batch(unittest.TestCase):
    @patch("register.exchange")
    @patch.dict("os.environ", {"STRIPE_KEY": "rk_live_fixture"})
    def test_account_and_scope(self, exchange):
        exchange.return_value = {"livemode": False}
        with self.assertRaises(ValueError):
            register.client("stripe", True)
        exchange.return_value = {"livemode": True, "id": "price_1UpcUnIKuwqUGLEpJPOgSpc4"}
        for apply in (False, True):
            request = register.client("stripe", apply)
            for path in ["/v1/prices", "/v1/checkout/sessions", "/v1/products/other"]:
                with self.assertRaises(ValueError):
                    request("POST", path, {}, "id")
            if not apply:
                with self.assertRaises(ValueError):
                    request("POST", "/v1/products", {}, "id")

    @patch("register.client")
    @patch("stripe_live.ensure_product")
    def test_conflict_before_first_write(self, ensure, client):
        ensure.side_effect = [{"state":"missing"}, {"state":"missing"}, RuntimeError()]
        with self.assertRaises(RuntimeError):
            register.run("stripe", True)
        self.assertTrue(all(not c.kwargs for c in ensure.call_args_list))

    @patch("register.exchange")
    @patch.dict("os.environ", {"PP_CLIENT":"client", "PP_SECRET":"fixture", "PP_APP":"app"})
    def test_paypal_app_mismatch(self, exchange):
        exchange.return_value = {"app_id":"wrong"}
        with self.assertRaises(ValueError):
            register.client("paypal", True)
        self.assertEqual(exchange.call_count, 1)

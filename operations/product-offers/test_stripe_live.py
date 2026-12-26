import unittest
from unittest.mock import Mock, call

from stripe_live import ensure_product

KEY = "agent-runtime"
TITLE = "Agent Runtime"
ID = "prod_re8ch_" + KEY
ITEM = {"id": ID, "name": TITLE, "livemode": True, "active": False,
        "metadata": {"re8ch_product": KEY}, "default_price": None}
GET = call("GET", "/v1/products?limit=100")


def page(*items, more=False):
    return {"data": list(items), "has_more": more}


class StripeProducts(unittest.TestCase):
    def test_read_only(self):
        request = Mock(return_value=page())
        self.assertEqual(ensure_product(request, KEY, TITLE), {"id": ID, "state": "missing"})
        self.assertEqual(request.call_args_list, [GET])

    def test_create_then_repeat(self):
        request = Mock(side_effect=[page(), ITEM, page(ITEM)])
        for state in ("created", "existing"):
            self.assertEqual(ensure_product(request, KEY, TITLE, apply=True), {"id": ID, "state": state})
        self.assertEqual(request.call_args_list, [GET, call("POST", "/v1/products", body={
            "id": ID, "name": TITLE, "active": "false", "metadata[re8ch_product]": KEY},
            request_id="register-v1-" + ID), GET])

    def test_ambiguous_transport_failure_reuses_idempotency_key(self):
        request = Mock(side_effect=[page(), TimeoutError(), page(), ITEM])
        with self.assertRaises(TimeoutError):
            ensure_product(request, KEY, TITLE, True)
        ensure_product(request, KEY, TITLE, True)
        self.assertEqual(request.call_args_list[1], request.call_args_list[3])

    def test_duplicate_on_later_page_even_after_match(self):
        other = dict(ITEM, id="different", name="  AGENT  runtime ", metadata={})
        request = Mock(side_effect=[page(ITEM, more=True), page(other)])
        with self.assertRaises(RuntimeError):
            ensure_product(request, KEY, TITLE, True)
        self.assertEqual(request.call_args_list, [GET, call("GET", "/v1/products?limit=100&starting_after=" + ID)])

    def test_refuse_drift_in_listing_and_write_response(self):
        for change in ({"active": True}, {"livemode": False}, {"metadata": {}},
                       {"name": "Unknown"}, {"default_price": "price_1"}, {"id": "other"}):
            bad = dict(ITEM, **change)
            for replies in ([page(bad)], [page(), bad]):
                request = Mock(side_effect=replies)
                with self.assertRaises(RuntimeError):
                    ensure_product(request, KEY, TITLE, True)
                self.assertEqual(request.call_count, len(replies))

    def test_fail_closed(self):
        for answer in (None, {}, page(more=True), page(ITEM, ITEM), {"data": []}):
            request = Mock(return_value=answer)
            with self.assertRaises(RuntimeError):
                ensure_product(request, KEY, TITLE, True)
            self.assertEqual(request.call_args_list, [GET])

    def test_invalid_input_never_calls_transport(self):
        request = Mock()
        for args in (("../x", TITLE, True), (KEY, " ", True), (KEY, TITLE, "false")):
            with self.assertRaises(ValueError):
                ensure_product(request, *args)
        request.assert_not_called()


if __name__ == "__main__":
    unittest.main()

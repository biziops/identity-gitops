"""Register dormant Stripe products only. The caller owns HTTP and credentials.

https://docs.stripe.com/api/products/create
https://docs.stripe.com/api/products/list
https://docs.stripe.com/api/idempotent_requests
"""

import re
import unicodedata
from urllib.parse import urlencode


def _name(value):
    if not isinstance(value, str) or not value.strip():
        raise ValueError("Missing product name")
    return " ".join(unicodedata.normalize("NFKC", value).casefold().split())


def _products(request):
    # Omit active so that archived products also participate in collision checks.
    query = {"limit": 100}
    seen = set()
    while True:
        page = request("GET", "/v1/products?" + urlencode(query))
        if (not isinstance(page, dict) or not isinstance(page.get("data"), list)
                or type(page.get("has_more")) is not bool):
            raise RuntimeError("Incomplete Stripe product list")
        rows = page["data"]
        for product in rows:
            if not isinstance(product, dict) or product.get("livemode") is not True:
                raise RuntimeError("Expected a live Stripe product")
            identifier = product.get("id")
            if not isinstance(identifier, str) or not identifier or identifier in seen:
                raise RuntimeError("Invalid or repeated Stripe product ID")
            seen.add(identifier)
            yield product
        if not page["has_more"]:
            return
        if not rows:
            raise RuntimeError("Stripe pagination did not advance")
        query["starting_after"] = rows[-1]["id"]


def _verify(product, identifier, key, title):
    if (not isinstance(product, dict) or product.get("id") != identifier
            or product.get("name") != title or product.get("livemode") is not True
            or product.get("active") is not False or product.get("default_price") is not None
            or not isinstance(product.get("metadata"), dict)
            or product["metadata"].get("re8ch_product") != key):
        raise RuntimeError(f"Unexpected Stripe product configuration for {key}")


def ensure_product(request, key, title, apply=False):
    """Inspect every page before creating. Never update or publish a product."""
    if not isinstance(key, str) or not re.fullmatch(r"[a-z0-9]+(?:-[a-z0-9]+)*", key) or len(key) > 100:
        raise ValueError("Invalid product slug")
    name = _name(title)
    if title != title.strip() or type(apply) is not bool:
        raise ValueError("Invalid product registration arguments")
    identifier = "prod_re8ch_" + key
    found = False
    for product in _products(request):
        same_name = _name(product.get("name")) == name
        if product["id"] == identifier:
            _verify(product, identifier, key, title)
            found = True
        elif same_name or (product.get("metadata") or {}).get("re8ch_product") == key:
            raise RuntimeError(f"Conflicting Stripe product for {key}")
    if found or not apply:
        return {"id": identifier, "state": "existing" if found else "missing"}

    body = {"id": identifier, "name": title, "active": "false", "metadata[re8ch_product]": key}
    created = request("POST", "/v1/products", body=body, request_id="register-v1-" + identifier)
    _verify(created, identifier, key, title)
    return {"id": identifier, "state": "created"}

"""Live provider catalog registration. No price, checkout or entitlement writes."""
import argparse
import base64
import http.client
import json
import os
from urllib.parse import urlencode

import paypal
import stripe_live

PRODUCTS = {
    "eighti-agent-runtime-v1": ("8i Agent Runtime API", "8iops/agent-runtime.v1"),
    "eighti-tool-catalog-v1": ("8i Tool Catalog API", "8iops/tool-catalog.v1"),
    "ledger-instance-v1": ("RE8CH Ledger Instance", "platform/application.ledger.v1"),
}


# Registered through the merchant dashboard. A future retry must never
# mint another product when a restricted API key cannot read these prices.
STRIPE_PRICES = {
    "eighti-agent-runtime-v1": ("prod_Vscqo3al9QxWma", "price_1Uqrb9IKuwqUGLEp84VHNUCL"),
    "eighti-tool-catalog-v1": ("prod_VscrGCp3BIkdeh", "price_1UqrbeIKuwqUGLEp6KoutN1J"),
    "ledger-instance-v1": ("prod_VscrU6DJUL3uKn", "price_1Uqrc5IKuwqUGLEpFFLM6YD8"),
}


def pinned_stripe(request, key, title, apply=False):
    if key not in STRIPE_PRICES:
        return stripe_live.ensure_product(request, key, title, apply)
    product, price = STRIPE_PRICES[key]
    row = request("GET", "/v1/prices/" + price)
    if not row or row.get("id") != price or row.get("product") != product or (
        row.get("livemode") is not True or row.get("active") is not True
        or row.get("currency") != "usd" or row.get("unit_amount") != 500
        or row.get("type") != "one_time" or row.get("recurring") is not None
    ):
        raise RuntimeError("unexpected registered price")
    return {"id": product, "price": price, "state": "existing"}


def exchange(host, method, path, headers, body=None):
    # http.client never forwards credentials across redirects.
    conn = http.client.HTTPSConnection(host, timeout=15)
    try:
        conn.request(method, path, body, headers)
        response = conn.getresponse()
        if response.status == 404 and method == "GET":
            return None
        if response.status not in (200, 201):
            raise RuntimeError(f"{host} {method} HTTP {response.status}")
        data = json.loads(response.read(2097153))
        if not isinstance(data, dict):
            raise ValueError("invalid provider response")
        return data
    finally:
        conn.close()


def client(provider, apply):
    stripe = provider == "stripe"
    host = "api.stripe.com" if stripe else "api-m.paypal.com"
    if stripe:
        token = os.environ["STRIPE_KEY"]
        if not token.startswith("rk_live_"):
            raise ValueError("restricted Live key required")
        anchor = exchange(host, "GET", "/v1/prices/price_1UpcUnIKuwqUGLEpJPOgSpc4",
                          {"Authorization": "Bearer " + token}) or {}
        if anchor.get("livemode") is not True or anchor.get("id") != "price_1UpcUnIKuwqUGLEpJPOgSpc4":
            raise ValueError("Stripe account mismatch")
    else:
        pair = os.environ["PP_CLIENT"] + ":" + os.environ["PP_SECRET"]
        auth = exchange(host, "POST", "/v1/oauth2/token", {
            "Authorization": "Basic " + base64.b64encode(pair.encode()).decode(),
            "Content-Type": "application/x-www-form-urlencoded",
        }, "grant_type=client_credentials")
        if not auth.get("app_id") or auth["app_id"] != os.environ["PP_APP"]:
            raise ValueError("PayPal app mismatch")
        token = auth["access_token"]
        anchor = exchange(host, "GET", "/v1/billing/plans/P-13532321JF201520ENMVQ4GQ",
                          {"Authorization": "Bearer " + token}) or {}
        if anchor.get("product_id") != "PROD-6XB645962B158553X":
            raise ValueError("PayPal seller mismatch")

    def request(method, path, body=None, request_id=None):
        root = "/v1/products" if stripe else "/v1/catalogs/products"
        headers = {"Authorization": "Bearer " + token}
        if method == "GET" and stripe and path in {"/v1/prices/" + price for _, price in STRIPE_PRICES.values()}:
            return exchange(host, method, path, headers)
        if method == "GET" and (path == root or path.startswith((root+"?", root+"/"))):
            return exchange(host, method, path, headers)
        if method != "POST" or not apply or path != root or not request_id:
            raise ValueError("operation outside product registration")
        headers["Idempotency-Key" if stripe else "PayPal-Request-Id"] = request_id
        headers["Content-Type"] = "application/x-www-form-urlencoded" if stripe else "application/json"
        if not stripe:
            headers["Prefer"] = "return=representation"
        return exchange(host, method, root, headers, urlencode(body) if stripe else json.dumps(body))
    return request


def run(provider, apply):
    ensure = pinned_stripe if provider == "stripe" else paypal.ensure_product
    request = client(provider, apply)
    # Finish checking the entire batch before creating its first item.
    preview = {k: ensure(request, k, title) for k, (title, _) in PRODUCTS.items()}
    for key, (title, service) in PRODUCTS.items():
        item = preview[key]
        if apply:
            item = ensure(request, key, title, apply=True)
            if ensure(request, key, title) != dict(item, state="existing"):
                raise RuntimeError("product readback mismatch")
        print(json.dumps(dict(item, service=service, provider=provider)), flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("provider", choices=["stripe", "paypal"])
    parser.add_argument("--register", action="store_true")
    args = parser.parse_args()
    try:
        run(args.provider, args.register)
    except Exception as exc:
        # Never include a provider response or authentication headers.
        reason = str(exc) if type(exc) is RuntimeError and str(exc).startswith(("api.stripe.com ", "api-m.paypal.com ")) else type(exc).__name__
        raise SystemExit(f"{args.provider} batch stopped: {reason}") from None

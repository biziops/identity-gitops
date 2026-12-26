"""Register software services via https://developer.paypal.com/api/catalog-products/v1.

The caller supplies an authenticated transport. Only catalog products are touched.
"""
import hashlib
import re
import unicodedata
import uuid

_PRODUCTS = "/v1/catalogs/products"


def _sku(key):
    if not isinstance(key, str) or not re.fullmatch(r"[a-z0-9]+(?:-[a-z0-9]+)*", key):
        raise ValueError("Invalid product slug")
    sku = "RE8CH-" + key.upper()
    if len(sku) > 50:
        # Double hyphen is reserved for shortened IDs, never a valid input slug.
        sku = sku[:28] + "--" + hashlib.sha256(key.encode()).hexdigest()[:20].upper()
    return sku


def _normalized(name):
    return " ".join(unicodedata.normalize("NFKC", name).casefold().split())


def _check_catalog(request, sku, title):
    # List responses are summaries. Scan all pages even when the intended ID
    # already exists, to detect name collisions elsewhere in the account.
    seen = set()
    page = 1
    expected = None
    normalized = _normalized(title)
    while True:
        result = request("GET", f"{_PRODUCTS}?page_size=20&page={page}&total_required=true")
        if not isinstance(result, dict):
            raise RuntimeError("PayPal catalog unavailable")
        pages, total = result.get("total_pages"), result.get("total_items")
        if (type(pages) is not int or not 0 <= pages <= 100000
                or type(total) is not int or not 0 <= total <= pages * 20
                or (expected is not None and expected != (pages, total))):
            raise RuntimeError("Invalid or changing PayPal pagination")
        expected = (pages, total)
        rows = result.get("products", [] if not total else None)
        if not isinstance(rows, list) or len(rows) > 20 or (total and not rows):
            raise RuntimeError("Incomplete PayPal catalog")
        for row in rows:
            if not isinstance(row, dict):
                raise RuntimeError("Invalid PayPal product summary")
            pid, name = row.get("id"), row.get("name")
            if (not isinstance(pid, str) or not pid.strip() or pid in seen
                    or not isinstance(name, str) or not name.strip()):
                raise RuntimeError("Invalid or duplicate PayPal product")
            if pid != sku and _normalized(name) == normalized:
                raise RuntimeError("PayPal product name belongs to another ID")
            if pid == sku and name != title:
                raise RuntimeError("PayPal product ID belongs to another name")
            seen.add(pid)
        if page >= pages:
            break
        page += 1
    if len(seen) != total:
        raise RuntimeError("Incomplete PayPal catalog")
    return sku in seen


def _check_detail(row, product):
    if not isinstance(row, dict) or any(row.get(k) != v for k, v in product.items()):
        raise RuntimeError("PayPal product detail mismatch")


def ensure_product(request, key, title, apply=False):
    """Resolve one stable SKU, returning its planned ID even on a read-only miss."""
    sku = _sku(key)
    if (not isinstance(title, str) or not 1 <= len(title) <= 127 or title != title.strip()
            or not title.isprintable() or type(apply) is not bool):
        raise ValueError("Invalid PayPal product title or apply flag")
    product = {"id": sku, "name": title, "type": "SERVICE"}
    path = f"{_PRODUCTS}/{sku}"
    listed = _check_catalog(request, sku, title)
    detail = request("GET", path)
    if detail is not None:
        _check_detail(detail, product)
        return {"id": sku, "state": "existing"}
    if listed:
        raise RuntimeError("PayPal product listed but unreadable")
    if not apply:
        return {"id": sku, "state": "missing"}

    # A transport error may follow a committed POST. A subsequent invocation
    # reconciles by SKU first and uses the same PayPal-Request-Id if retried.
    request_id = str(uuid.uuid5(uuid.NAMESPACE_URL, f"https://api-m.paypal.com{path}"))
    created = request("POST", _PRODUCTS, body=product, request_id=request_id)
    if not isinstance(created, dict) or created.get("id") != sku:
        raise RuntimeError("Unexpected PayPal creation response")
    _check_detail(request("GET", path), product)
    return {"id": sku, "state": "created"}

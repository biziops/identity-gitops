"""Reviewed offer terms. No provider or database access."""
import json
import re


def unique_fields(pairs):
    result = dict(pairs)
    if len(result) != len(pairs):
        raise ValueError("duplicate price field")
    return result


def load_prices(path):
    rows = json.loads(path.read_text(), object_pairs_hook=unique_fields)
    plans = {}
    common = {"plan", "title", "service", "seller", "meter", "unit", "bundle",
              "usd_minor", "checkout", "checkout_usd_minor"}
    for row in rows:
        key = row["plan"]
        siren = row["service"] == "siren-observer/observability.v1"
        extra = ({"included", "usage_cap_usd_minor"} if siren else
                 {"stripe_product", "stripe_price", "cny_catalog_minor"})
        if set(row) != common | extra or key in plans or not re.fullmatch(r"[a-z0-9-]+-v[1-9][0-9]*", key):
            raise ValueError(f"invalid or duplicate offer {key}")
        for field, value in row.items():
            if field.endswith("_minor") or field in ("included", "bundle"):
                if type(value) is not int or value < (0 if field == "included" else 1):
                    raise ValueError(f"invalid {key} {field}")
            elif not isinstance(value, str) or not value.strip():
                raise ValueError(f"empty {key} {field}")
        if not siren:
            if row["checkout"] != "prepaid":
                raise ValueError("unsupported wallet checkout")
            for field, prefix in (("stripe_price", "price_"), ("stripe_product", "prod_")):
                if not re.fullmatch(prefix + "[A-Za-z0-9]+", row[field]) or any(
                        previous.get(field) == row[field] for previous in plans.values()):
                    raise ValueError(f"invalid or reused {field}")
        plans[key] = row
    if not plans:
        raise ValueError("empty price book")
    return plans


if __name__ == "__main__":
    import sys
    from pathlib import Path

    old = load_prices(Path(sys.argv[1]))
    new = load_prices(Path(sys.argv[2]))
    for key, offer in old.items():
        if new.get(key) != offer:
            raise SystemExit(f"{key}: retain existing terms and add a new version")

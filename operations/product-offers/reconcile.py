"""Compare a read-only audit export with the reviewed CNY baseline."""
import csv
from decimal import Decimal
from pathlib import Path

ROOT = Path(__file__).parent


def compare(rows):
    with (ROOT / "platform.csv").open() as f:
        expected = {(r["service_ref"], r["meter_code"]): r for r in csv.DictReader(f)}
    from register import PLANS
    for p in PLANS.values():
        if "cny_catalog_minor" in p:
            expected[p["service"], p["meter"]] = dict(
                bundle_quantity=p["bundle"], amount_minor=p["cny_catalog_minor"],
                display_unit="instance-hour" if p["unit"] == "second" else "call")
    for row in rows:
        key = row["service_ref"], row["meter_code"]
        baseline = expected.pop(key, None)
        if row["price_status"] != "ok":
            yield (*key, row["price_status"])
        elif baseline is None:
            yield (*key, "untracked")
        elif (row["currency"] != "CNY" or row["pricing_mode"] != "metered"
              or row["display_unit"] != baseline["display_unit"]
              or any(Decimal(row[k]) != Decimal(baseline[k]) for k in ("bundle_quantity", "amount_minor"))):
            yield (*key, "changed")
    for key in sorted(expected):
        yield (*key, "missing_from_export")


if __name__ == "__main__":
    import sys

    writer = csv.writer(sys.stdout)
    writer.writerow(["service_ref", "meter_code", "review"])
    findings = list(compare(csv.DictReader(sys.stdin)))
    writer.writerows(findings)
    sys.exit(bool(findings))

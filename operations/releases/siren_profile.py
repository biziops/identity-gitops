"""Render only reviewed payment-registry settings. No cluster operations."""
from __future__ import annotations

import argparse
import copy
from pathlib import Path

import yaml

from unified_bundle import canonical, digest

BASELINE = "sha256:ef8889847997d2a994b273997409bc39a46b8fed70c9e70e24b1b794413e0a68"
PROFILES = ("disabled", "checkout", "stripe-mandates", "paypal-mandates", "both-mandates")
MANIFESTS = ("clusters/re8ch/supplier-runtime.yaml", "releases/identity-access-domain-payments/resources.yaml")


def settings(disabled, profile):
    if digest(canonical(disabled)) != BASELINE or profile not in PROFILES:
        raise ValueError("unreviewed Siren environment or profile")
    result = copy.deepcopy(disabled)
    if profile == "disabled":
        return result
    for entry in result:
        if entry["name"] in ("SOFTWARE_LIVE_CHECKOUT", "SOFTWARE_USAGE_CHECKOUT"):
            entry["value"] = "enabled"
        ref = entry.get("valueFrom", {}).get("secretKeyRef", {})
        if ref.get("name") in ("siren-stripe-live", "siren-paypal-live"):
            # The old replica remains available until both bindings are present.
            ref["optional"] = False
    flags = {
        "SOFTWARE_WALLET_CHECKOUT": True,
        "SOFTWARE_STRIPE_OFF_SESSION": profile in ("stripe-mandates", "both-mandates"),
        "SOFTWARE_PAYPAL_VAULT": profile in ("paypal-mandates", "both-mandates"),
    }
    result.extend({"name": key, "value": "enabled" if enabled else "disabled"}
                  for key, enabled in flags.items())
    return result


def resolve(env):
    if digest(canonical(env)) == BASELINE:
        return env, "disabled"
    baseline = copy.deepcopy(env[:-3])
    for entry in baseline:
        if entry["name"] in ("SOFTWARE_LIVE_CHECKOUT", "SOFTWARE_USAGE_CHECKOUT"):
            entry["value"] = "disabled"
        ref = entry.get("valueFrom", {}).get("secretKeyRef", {})
        if ref.get("name") in ("siren-stripe-live", "siren-paypal-live"):
            ref["optional"] = True
    for profile in PROFILES[1:]:
        if canonical(settings(baseline, profile)) == canonical(env):
            return baseline, profile
    raise ValueError("unrecognized Siren profile")


def render(source, profile):
    deployment, = (o for o in yaml.safe_load_all(source) if o and o["kind"] == "Deployment"
                   and o["metadata"]["namespace"] == "payments"
                   and o["metadata"]["name"] == "nuclio-payment-registry-api")
    container, = deployment["spec"]["template"]["spec"]["containers"]
    baseline, _ = resolve(container["env"])
    def dump(entries):
        return "".join("        " + line for line in yaml.safe_dump(entries, sort_keys=False).splitlines(True))
    old = dump(container["env"][-(8 if len(container["env"]) == len(baseline) else 11):])
    new = settings(baseline, profile)[len(baseline)-8:]
    if source.count(old) != 1:
        raise ValueError("Siren block absent or ambiguous")
    return source.replace(old, dump(new))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("profile", choices=PROFILES)
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[2]
    edits = {root / name: render((root / name).read_text(), args.profile) for name in MANIFESTS}
    for path, result in edits.items():
        path.write_text(result)

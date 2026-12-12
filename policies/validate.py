#!/usr/bin/env python3
from pathlib import Path
import sys
import subprocess
import yaml

root = Path(__file__).resolve().parents[1]
policy = yaml.safe_load((root / "policies/domain.yaml").read_text())
documents = [d for d in yaml.safe_load_all(subprocess.check_output(["kubectl", "kustomize", str(root / "clusters/re8ch")], text=True)) if d]
seen = set()
errors = []
for doc in documents:
    meta = doc.get("metadata", {})
    identity = (doc.get("apiVersion"), doc.get("kind"), meta.get("namespace", ""), meta.get("name"))
    if meta.get("namespace") not in policy["allowedNamespaces"]:
        errors.append(f"outside supplier namespaces: {identity}")
    if doc.get("kind") in {"Namespace", "TenantNamespace", "ClusterRole", "ClusterRoleBinding"}:
        errors.append(f"cluster-scoped ownership belongs to the platform authority: {doc.get('kind')}/{meta.get('name')}")
    if doc.get("kind") == "Secret" or "sops" in doc:
        errors.append(f"portable Secret authority is forbidden in Identity GitOps: {identity}")
    if identity in seen:
        errors.append(f"duplicate object: {identity}")
    seen.add(identity)
for item in policy.get("forbidden", []):
    identity = (item["apiVersion"], item["kind"], item.get("namespace", ""), item["name"])
    if identity in seen:
        errors.append(f"product-owned object is forbidden: {identity}")
if errors:
    print("\n".join(errors), file=sys.stderr)
    raise SystemExit(1)
print(f"validated {policy['domain']}: {len(documents)} objects")

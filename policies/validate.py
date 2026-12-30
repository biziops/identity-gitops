#!/usr/bin/env python3
from pathlib import Path
import sys
import subprocess
import yaml

root = Path(__file__).resolve().parents[1]
policy = yaml.safe_load((root / "policies/domain.yaml").read_text())
documents = [d for d in yaml.safe_load_all(subprocess.check_output(["kubectl", "kustomize", str(root / "clusters/re8ch")], text=True)) if d]
# Only the reviewed migration pairs may cross into the customer database namespace.
migration = "identity-access-domain-supabase-pg-re8ch"
contract = yaml.safe_load((root / "contracts" / (migration + ".yaml")).read_text())["spec"]
namespace = contract["target"]["namespace"]
names = contract["authorization"]["objectNames"]
if namespace != "supabase-pg-re8ch" or sorted(names) != ["billing-catalog-approval-v1", "billing-catalog-collaboration-v1", "billing-catalog-direct-v1", "billing-catalog-eighti-meta-v1", "billing-catalog-installed-v1", "billing-catalog-invocation-v1", "billing-catalog-native-mcp-v1", "billing-catalog-openapi-grant-v1", "billing-catalog-provider-v1", "billing-catalog-publication-v1", "billing-eighti-confirm-v1", "billing-eighti-health-v1", "billing-eighti-hive-v2", "billing-eighti-inbox-v1", "billing-eighti-install-v2", "billing-eighti-mailcheck-v1", "billing-eighti-maildiag-v1", "billing-eighti-mesh-v1", "billing-eighti-meta-v1", "billing-eighti-peer-v1", "billing-eighti-read-v1", "billing-eighti-renew-v1", "billing-eighti-resolver-v1", "billing-eighti-resolver-v2", "billing-eighti-services-v1", "billing-eighti-subscription-v1"]:
    raise SystemExit("unexpected billing migration scope")
expected = {
    (api, kind, namespace, name)
    for name in names
    for api, kind in (("v1", "ConfigMap"), ("batch/v1", "CronJob" if name == "billing-eighti-mesh-v1" else "Job"))
}
release = subprocess.check_output(["kubectl", "kustomize", str(root / "releases" / migration)], text=True)
remaining = [doc for doc in yaml.safe_load_all(release) if doc]
seen = set()
errors = []
for doc in documents:
    meta = doc.get("metadata", {})
    identity = (doc.get("apiVersion"), doc.get("kind"), meta.get("namespace", ""), meta.get("name"))
    if identity in expected and doc in remaining:
        remaining.remove(doc)
    elif meta.get("namespace") not in policy["allowedNamespaces"]:
        errors.append(f"outside supplier namespaces: {identity}")
    if doc.get("kind") in {"Namespace", "TenantNamespace", "ClusterRole", "ClusterRoleBinding"}:
        errors.append(f"cluster-scoped ownership belongs to the platform authority: {doc.get('kind')}/{meta.get('name')}")
    if doc.get("kind") == "Secret" or "sops" in doc:
        errors.append(f"portable Secret authority is forbidden in Identity GitOps: {identity}")
    if identity in seen:
        errors.append(f"duplicate object: {identity}")
    seen.add(identity)
if remaining or not expected.issubset(seen):
    errors.append("billing migration must match the complete reviewed release")
for item in policy.get("forbidden", []):
    identity = (item["apiVersion"], item["kind"], item.get("namespace", ""), item["name"])
    if identity in seen:
        errors.append(f"product-owned object is forbidden: {identity}")
if errors:
    print("\n".join(errors), file=sys.stderr)
    raise SystemExit(1)
print(f"validated {policy['domain']}: {len(documents)} objects")

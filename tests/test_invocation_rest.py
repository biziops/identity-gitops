from pathlib import Path

import yaml


def test_internal_invocation_isolation():
    root = Path(__file__).resolve().parents[1] / "clusters/re8ch"
    deploy, service, policy = yaml.safe_load_all((root / "invocation-rest.yaml").read_text())
    assert service["metadata"]["name"] == "supabase-billing-rest-rw"
    assert service["spec"]["type"] == "ClusterIP"
    assert service["spec"]["ports"] == [{"name": "http", "port": 3000, "targetPort": "http"}]
    pod = deploy["spec"]["template"]
    selector = service["spec"]["selector"]
    assert selector == policy["spec"]["podSelector"]["matchLabels"]
    assert selector.items() <= pod["metadata"]["labels"].items()
    assert policy["spec"]["ingress"] == [{
        "from": [{"namespaceSelector": {"matchLabels": {"kubernetes.io/metadata.name": "tenant-infrastructure"}},
                  "podSelector": {"matchLabels": {"app": "tenant-control-controller"}}}],
        "ports": [{"protocol": "TCP", "port": 3000}]}]
    container, = pod["spec"]["containers"]
    env = {v["name"]: v for v in container["env"]}
    assert env["PGRST_DB_SCHEMAS"]["value"] == "invocation_api"
    assert "PGRST_DB_ANON_ROLE" not in env
    assert env["PGRST_JWT_SECRET"]["valueFrom"]["secretKeyRef"]["name"] == "supabase-billing-secrets"
    for item in yaml.safe_load_all((root / "supplier-runtime.yaml").read_text()):
        if not item or item["metadata"].get("namespace") != "supabase-billing":
            continue
        if item["kind"] == "Service" and item["spec"].get("selector"):
            assert not item["spec"]["selector"].items() <= pod["metadata"]["labels"].items()
        if item["kind"] == "Deployment":
            assert not selector.items() <= item["spec"]["template"]["metadata"]["labels"].items()

from pathlib import Path

import yaml


ROOT = Path(__file__).resolve().parents[1]


def objects():
    return [item for item in yaml.safe_load_all((ROOT / "clusters/re8ch/resources.yaml").read_text()) if item]


def egress_release_objects():
    path = ROOT / "releases/identity-access-domain-egress-fabric/resources.yaml"
    return [item for item in yaml.safe_load_all(path.read_text()) if item]


def test_subscription_consumers_keep_the_existing_bounded_code_object():
    resources = objects()
    consumers = {"access-subscription", "access-controller", "access-rule-sync"}
    deployments = {
        item["metadata"]["name"]: item
        for item in resources
        if item.get("kind") == "Deployment" and item.get("metadata", {}).get("name") in consumers
    }
    assert deployments.keys() == consumers
    for deployment in deployments.values():
        code_volumes = [
            volume["configMap"]["name"]
            for volume in deployment["spec"]["template"]["spec"]["volumes"]
            if "configMap" in volume and volume["configMap"]["name"].startswith("access-subscription-code-")
        ]
        assert code_volumes == ["access-subscription-code-9b5k4f4ddb"]


def test_egress_release_uses_independent_publication_and_direct_listeners():
    resources = egress_release_objects()
    configmaps = {
        item["metadata"]["name"]: item
        for item in resources
        if item.get("kind") == "ConfigMap"
    }

    code = configmaps["access-subscription-code-9b5k4f4ddb"]["data"]
    assert '"version": "20261203-independent-publication-2"' in code["publication-manifest.json"]
    assert "MIN_PUBLICATION_THROUGHPUT_MBPS = 30" in code["core.py"]
    assert '"direct-la-anytls"' in code["publication-manifest.json"]
    assert '"direct-la-hysteria2"' in code["publication-manifest.json"]
    assert '"direct-kl-anytls"' in code["publication-manifest.json"]
    assert '"direct-cn-anytls"' in code["publication-manifest.json"]

    for name in ("personal-access-mihomo", "edge-access-anytls"):
        config = configmaps[name]["data"]["config.yaml"]
        assert "proxy: DIRECT" in config
        assert "MATCH,DIRECT" in config
        assert "NODE-SMART-EGRESS" not in config

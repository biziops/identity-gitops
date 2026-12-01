from pathlib import Path

import yaml


ROOT = Path(__file__).resolve().parents[1]


def objects():
    return [item for item in yaml.safe_load_all((ROOT / "clusters/re8ch/resources.yaml").read_text()) if item]


def test_subscription_code_withdraws_unqualified_publications_and_rolls_consumers():
    resources = objects()
    config = next(
        item
        for item in resources
        if item.get("kind") == "ConfigMap"
        and item.get("metadata", {}).get("name") == "access-subscription-code-9b5k4f4ddb"
    )
    core = config["data"]["core.py"]
    assert 'SHADOWROCKET_PROFILE_REVISION = "20261202-transport-qualified-4"' in core
    assert "TRANSPORT_QUALIFIED_PUBLICATION_IDS" in core
    qualified_block = core.split("TRANSPORT_QUALIFIED_PUBLICATION_IDS", 1)[1].split("})", 1)[0]
    assert '"direct-la2-anytls"' not in qualified_block
    assert '"direct-de-anytls"' not in qualified_block

    consumers = {"access-subscription", "access-controller", "access-rule-sync"}
    deployments = {
        item["metadata"]["name"]: item
        for item in resources
        if item.get("kind") == "Deployment" and item.get("metadata", {}).get("name") in consumers
    }
    assert deployments.keys() == consumers
    for deployment in deployments.values():
        assert deployment["spec"]["template"]["metadata"]["annotations"]["access.re8ch.com/code-revision"] == "20261202-transport-qualified-4"

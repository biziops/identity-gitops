import pytest
import yaml

from operations.observability.cluster import embed


def test_private_scrape_examples_are_reproducible():
    original = embed.TARGET.read_text()
    result = embed.render(original)
    assert embed.render(result) == result
    docs = list(yaml.safe_load_all(result))
    config, = [item["data"] for item in docs if item["kind"] == "ConfigMap" and item["metadata"]["name"] == embed.NAME]
    assert len([k for k in config if k.startswith("metrics-")]) == 5
    for source, target, path in [
        ("biziops", "127.0.0.1:9787", "/metrics"),
        ("bifurcate", "birfucate-metering.observability-ai.svc:9791", "/metrics/health"),
    ]:
        prom = yaml.safe_load(config[f"metrics-{source}-vmagent.yaml"])
        otel = yaml.safe_load(config[f"metrics-{source}-otel.yaml"])
        assert otel["receivers"]["prometheus/biziops"]["config"] == prom
        assert otel["exporters"]["otlphttp/biziops"] == {
            "endpoint": "${env:BIZIOPS_OTLP_ENDPOINT}",
            "headers": {"Authorization": "${env:BIZIOPS_OTLP_AUTHORIZATION}"},
        }
        job, = prom["scrape_configs"]
        assert job["static_configs"] == [{"targets": [target]}]
        assert job.get("metrics_path", "/metrics") == path
        if source == "bifurcate":
            assert job["follow_redirects"] is False


def test_unmanaged_reference_is_not_replaced():
    managed = embed.render(embed.TARGET.read_text())
    with pytest.raises(ValueError):
        embed.render(managed.replace(embed.BEGIN, "").replace(embed.END, ""))


def test_public_service_is_rejected():
    with pytest.raises(ValueError):
        embed.examples({"spec": {"type": "NodePort"}})

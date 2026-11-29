from pathlib import Path

import yaml


ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "clusters/re8ch/supabase-pg-re8ch-kong-authority.yaml"
RELEASE = ROOT / "releases/identity-access-domain-supabase-pg-re8ch/resources.yaml"


def load(path):
    return [item for item in yaml.safe_load_all(path.read_text()) if item]


def by_identity(path):
    return {
        (item["kind"], item["metadata"]["name"]): item
        for item in load(path)
    }


def test_kong_routes_dashboard_through_the_studio_service():
    source = by_identity(SOURCE)
    config = source[("ConfigMap", "supabase-kong-config")]
    assert "url: http://supabase-studio:3000/" in config["data"]["kong.yml"]
    assert "192.168.88.251:3000" not in config["data"]["kong.yml"]

    deployment = source[("Deployment", "supabase-kong")]
    annotations = deployment["spec"]["template"]["metadata"]["annotations"]
    assert annotations["re8ch.com/kong-config-revision"] == "studio-service-v1"


def test_generated_release_contains_the_kong_authority_objects():
    release = by_identity(RELEASE)
    assert ("ConfigMap", "supabase-kong-config") in release
    assert ("Deployment", "supabase-kong") in release

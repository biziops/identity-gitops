from pathlib import Path
import subprocess

import yaml


ROOT = Path(__file__).resolve().parents[1]


def render(path):
    return subprocess.check_output(["kubectl", "kustomize", path], cwd=ROOT, text=True)


def test_staged_pillars_installation():
    objects = list(yaml.safe_load_all(render("customers/pillars")))
    assert sorted(obj["kind"] for obj in objects) == ["Deployment", "Service"]
    for obj in objects:
        assert obj["metadata"]["namespace"] == "pillars-infra-identity"
        assert obj["metadata"]["name"] == "pillars-identity-auth"
    specs = {obj["kind"]: obj["spec"] for obj in objects}
    service, deployment = specs["Service"], specs["Deployment"]
    assert deployment["replicas"] == 0
    assert service["type"] == "ClusterIP"
    assert service["selector"] == deployment["selector"]["matchLabels"]
    assert service["selector"] == deployment["template"]["metadata"]["labels"]
    assert service["ports"] == [{"name": "http", "port": 9999, "targetPort": "http"}]
    pod = deployment["template"]["spec"]
    assert pod["automountServiceAccountToken"] is False
    auth, = pod["containers"]
    assert auth["image"] in (ROOT / "postgres/upstream.images").read_text().splitlines()
    assert auth["image"].startswith("docker.io/supabase/gotrue:v2.196.0@sha256:")
    assert auth["ports"] == [{"name": "http", "containerPort": 9999}]
    env = {entry["name"]: entry for entry in auth["env"]}
    assert len(env) == len(auth["env"])
    assert env["PORT"]["value"] == "9999"
    for name in ["API_EXTERNAL_URL", "GOTRUE_JWT_ISSUER"]:
        assert env[name]["value"] == "https://db-rw.pilrs.org/auth/v1"
    assert env["GOTRUE_EXPERIMENTAL_PROVIDER_LINKING_DOMAINS"]["value"] == (
        "custom:re8ch-userhub=re8ch-userhub"
    )
    assert env["GOTRUE_DISABLE_SIGNUP"]["value"] == "true"
    assert env["GOTRUE_EXTERNAL_EMAIL_ENABLED"]["value"] == "false"
    assert env["GOTRUE_SECURITY_DB_ENCRYPTION_ENCRYPT"]["value"] == "true"
    refs = {name: item["valueFrom"] for name, item in env.items() if "valueFrom" in item}
    assert refs == {
        "GOTRUE_" + name: {"secretKeyRef": {"name": "identity-auth", "key": key}}
        for name, key in {
            "DB_DATABASE_URL": "DATABASE_URL",
            "JWT_SECRET": "JWT_SECRET",
            "JWT_KEYS": "JWT_KEYS",
            "SECURITY_DB_ENCRYPTION_ENCRYPTION_KEY": "DB_ENCRYPTION_KEY",
            "SECURITY_DB_ENCRYPTION_DECRYPTION_KEYS": "DB_DECRYPTION_KEYS",
        }.items()
    }


def test_existing_delivery_excludes_staged_customer():
    for path in ["clusters/re8ch", "releases/identity-access-domain-auth"]:
        active = render(path)
        assert "pillars-identity-auth" not in active
        assert "db-rw.pilrs.org" not in active

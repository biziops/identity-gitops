from pathlib import Path

import yaml


ROOT = Path(__file__).resolve().parents[1]
NAME = "supabase-codex-session-presence-v1"


def test_codex_session_presence_migration_is_bounded_and_private():
    config, job = list(yaml.safe_load_all(
        (ROOT / "clusters/re8ch/codex-session-presence.yaml").read_text()
    ))
    assert config["metadata"] == {"name": NAME, "namespace": "supabase-identity"}
    assert job["metadata"] == config["metadata"]
    assert job["spec"]["template"]["spec"]["volumes"][0]["configMap"]["name"] == NAME
    assert "@sha256:" in job["spec"]["template"]["spec"]["containers"][0]["image"]

    migration = config["data"]["migration.sql"]
    for function in (
        "upsert_my_codex_session_agent",
        "end_my_codex_session_agent",
        "prune_expired_codex_session_agents",
    ):
        assert f"api.{function}" in migration
    assert "enable row level security" in migration
    assert "revoke all on core.ephemeral_agent_sessions" in migration
    assert "grant execute" in migration and "to authenticated" in migration
    for private_value in ("prompt", "command", "tool_arguments", "model_output", "credential"):
        assert private_value not in migration


def test_codex_session_presence_is_in_signed_release_and_exact_executor_scope():
    resources = [item for item in yaml.safe_load_all(
        (ROOT / "releases/identity-access-domain-supabase-identity/resources.yaml").read_text()
    ) if item]
    identities = {(item["kind"], item["metadata"]["name"]) for item in resources}
    assert ("ConfigMap", NAME) in identities
    assert ("Job", NAME) not in identities

    contract = yaml.safe_load(
        (ROOT / "contracts/identity-access-domain-supabase-identity.yaml").read_text()
    )
    authorization = contract["spec"]["authorization"]
    assert NAME in authorization["objectNames"]
    assert f"batch/Job/supabase-identity/{NAME}" not in authorization["forceConflictObjects"]
    assert f"core/ConfigMap/supabase-identity/{NAME}" in authorization["forceConflictObjects"]

    documents = list(yaml.safe_load_all(
        (ROOT / "operations/releases/domain-access.yaml").read_text()
    ))
    role = next(item for item in documents if item["kind"] == "Role"
                and item["metadata"]["name"] == "identity-access-domain-supabase-identity")
    for kind in ("jobs", "configmaps"):
        rule = next(item for item in role["rules"]
                    if item["resources"] == [kind] and "resourceNames" in item)
        assert (NAME in rule["resourceNames"]) is (kind == "configmaps")

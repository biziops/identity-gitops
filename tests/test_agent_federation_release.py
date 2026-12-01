from pathlib import Path

import yaml


ROOT = Path(__file__).resolve().parents[1]
CHANNELS = ROOT / "clusters/re8ch/agent-federation-channels.yaml"
DISPATCH = ROOT / "clusters/re8ch/agent-federation-dispatch.yaml"


def test_federation_migrations_are_ordered_and_bounded():
    resources = yaml.safe_load((ROOT / "clusters/re8ch/kustomization.yaml").read_text())["resources"]
    assert resources.index("agent-federation-channels.yaml") < resources.index("agent-federation-dispatch.yaml")

    for path, expected in (
        (CHANNELS, "supabase-agent-federation-channels-v1"),
        (DISPATCH, "supabase-agent-federation-dispatch-v1"),
    ):
        config_map, job = list(yaml.safe_load_all(path.read_text()))
        assert config_map["metadata"]["name"] == expected
        assert job["metadata"]["name"] == expected
        pod = job["spec"]["template"]["spec"]
        assert pod["automountServiceAccountToken"] is False
        assert pod["restartPolicy"] == "Never"
        assert pod["containers"][0]["image"].startswith("docker.io/library/postgres@sha256:")

    dispatch = DISPATCH.read_text()
    assert "api.agent_child_runs_for_agent" in dispatch
    assert "r.tenant_ref = v_tenant and r.parent_agent_ref = p_agent_ref" in dispatch
    assert "order by r.created_at desc\n      limit 100" in dispatch
    assert "'dispatchToken'" not in dispatch.split("api.agent_child_runs_for_agent", 1)[1]
    assert "'dispatchOwner'" not in dispatch.split("api.agent_child_runs_for_agent", 1)[1]
    assert (
        "revoke all on function api.agent_child_runs_for_agent(text,text) "
        "from public, anon, authenticated" in dispatch
    )
    assert (
        "grant execute on function api.agent_child_runs_for_agent(text,text) "
        "to service_role" in dispatch
    )


def test_generated_release_contract_contains_federation_jobs():
    contract = yaml.safe_load(
        (ROOT / "contracts/identity-access-domain-supabase-identity.yaml").read_text()
    )
    names = set(contract["spec"]["authorization"]["objectNames"])
    inventory = set(contract["spec"]["authorization"]["forceConflictObjects"])
    for name in (
        "supabase-agent-federation-channels-v1",
        "supabase-agent-federation-dispatch-v1",
    ):
        assert name in names
        assert f"batch/Job/supabase-identity/{name}" in inventory
        assert f"core/ConfigMap/supabase-identity/{name}" in inventory

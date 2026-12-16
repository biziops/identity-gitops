from pathlib import Path

import yaml


ROOT = Path(__file__).resolve().parents[1]


def test_open_oauth_route_is_post_only_and_exact():
    route = yaml.safe_load((ROOT / "clusters/re8ch/open-oauth-route.yaml").read_text())
    assert route["spec"]["hostnames"] == ["open.service.re8ch.com"]
    expected = {
        "/oauth-applications/v1/register": "/rpc/create_oauth_application",
        "/oauth-applications/v1/list": "/rpc/my_oauth_applications",
        "/oauth-applications/v1/lifecycle": "/rpc/set_oauth_application_lifecycle",
        "/oauth-applications/v1/rotate-secret": "/rpc/rotate_oauth_application_secret",
    }
    observed = {}
    for rule in route["spec"]["rules"]:
        match = rule["matches"][0]
        assert match == {"method": "POST", "path": {"type": "Exact", "value": match["path"]["value"]}}
        assert rule["backendRefs"] == [{"name": "supabase-identity-rest", "port": 3000}]
        observed[match["path"]["value"]] = rule["filters"][0]["urlRewrite"]["path"]["replaceFullPath"]
    assert observed == expected


def test_oauth_migration_authority_is_single_versioned_source():
    config, job = list(yaml.safe_load_all(
        (ROOT / "clusters/re8ch/oauth-application-runtime.yaml").read_text()
    ))
    assert config["metadata"]["name"] == "supabase-oauth-application-runtime-v2"
    assert job["metadata"]["name"] == config["metadata"]["name"]
    assert job["spec"]["template"]["spec"]["volumes"][0]["configMap"]["name"] == config["metadata"]["name"]
    assert "@sha256:" in job["spec"]["template"]["spec"]["containers"][0]["image"]
    migration = config["data"]["migration.sql"]
    for function in ("create_oauth_application", "my_oauth_applications",
                     "set_oauth_application_lifecycle", "rotate_oauth_application_secret"):
        assert f"api.{function}" in migration
    assert "grant execute" in migration and "to authenticated" in migration
    assert "alter function core.active_oauth_org(uuid) owner to supabase_auth_admin" in migration
    assert "alter function core.can_manage_oauth_application(uuid, uuid) owner to supabase_auth_admin" in migration
    assert "alter function api.create_oauth_application(text,jsonb,text,text,text,text) owner to supabase_auth_admin" in migration
    assert "p_token_endpoint_auth_method text default null" in migration
    assert "token_endpoint_auth_method = 'client_secret_post'" in migration
    assert "public.gen_salt('bf'" not in migration
    assert migration.count("public.digest(convert_to(v_secret, 'UTF8'), 'sha256')") == 2


def test_litellm_uses_open_oauth_instead_of_a_static_client_seed():
    kustomization = (ROOT / "clusters/re8ch/kustomization.yaml").read_text()
    assert "litellm-userhub-oauth.yaml" not in kustomization
    assert not (ROOT / "clusters/re8ch/litellm-userhub-oauth.yaml").exists()


def test_static_release_contains_route_and_reviewed_runtime_job():
    resources = list(yaml.safe_load_all(
        (ROOT / "releases/identity-access-domain-supabase-identity/resources.yaml").read_text()
    ))
    identities = {(item["kind"], item["metadata"]["name"]) for item in resources}
    assert ("HTTPRoute", "supabase-identity-open-oauth") in identities
    assert ("ConfigMap", "supabase-oauth-application-runtime-v2") in identities
    assert ("Job", "supabase-oauth-application-runtime-v2") in identities
    cohort = yaml.safe_load((ROOT / "operations/releases/domain-cohort.json").read_text())
    assert "batch/Job/supabase-identity/supabase-oauth-application-runtime-v2" not in {
        item["identity"] for item in cohort["deferred"]
    }


def test_identity_release_can_create_reviewed_runtime_objects():
    contract = yaml.safe_load((ROOT / "contracts/identity-access-domain-supabase-identity.yaml").read_text())
    authorization = contract["spec"]["authorization"]
    assert authorization["requireExisting"] is False
    assert "supabase-oauth-application-runtime-v2" in authorization["objectNames"]


def test_identity_executor_can_create_only_named_reviewed_objects():
    documents = list(yaml.safe_load_all((ROOT / "operations/releases/domain-access.yaml").read_text()))
    role = next(item for item in documents if item["kind"] == "Role"
                and item["metadata"]["name"] == "identity-access-domain-supabase-identity")
    named_configmaps = next(rule for rule in role["rules"] if rule["apiGroups"] == [""]
                            and rule["resources"] == ["configmaps"] and "resourceNames" in rule)
    create_configmaps = next(rule for rule in role["rules"] if rule["apiGroups"] == [""]
                             and rule["resources"] == ["configmaps"] and rule["verbs"] == ["create"])
    assert "supabase-oauth-application-runtime-v2" in named_configmaps["resourceNames"]
    assert "resourceNames" not in create_configmaps
    named_jobs = next(rule for rule in role["rules"] if rule["apiGroups"] == ["batch"]
                      and rule["resources"] == ["jobs"] and "resourceNames" in rule)
    create_jobs = next(rule for rule in role["rules"] if rule["apiGroups"] == ["batch"]
                       and rule["resources"] == ["jobs"] and rule["verbs"] == ["create"])
    assert "supabase-oauth-application-runtime-v2" in named_jobs["resourceNames"]
    assert named_jobs["verbs"] == ["get", "patch", "update"]
    assert "resourceNames" not in create_jobs
    assert all("delete" not in rule["verbs"] for rule in role["rules"]
               if rule["resources"] == ["jobs"])
    assert role["metadata"]["annotations"] == {
        "delivery.re8ch.com/access-policy-revision": "openoauth-job-v2"
    }


def test_release_gates_prove_openoauth_job_access_and_high_risk_denials():
    for workflow in ("identity-access-reconcile.yml", "static-release.yml"):
        source = (ROOT / ".github/workflows" / workflow).read_text()
        for required in (
            "get job/supabase-oauth-application-runtime-v2",
            "patch job/supabase-oauth-application-runtime-v2",
            "update job/supabase-oauth-application-runtime-v2",
            "create jobs.batch",
        ):
            assert (required in source) == (workflow == "static-release.yml")
        for denied in (
            "delete jobs.batch", "get secrets", "get pods --subresource=log",
            "create serviceaccounts --subresource=token", "impersonate users",
        ):
            assert denied in source


def test_open_oauth_has_an_exact_non_pruning_release_contract():
    contract = yaml.safe_load((ROOT / "contracts/operations/identity-access-openoauth-runtime.yaml").read_text())
    assert contract["spec"]["authorization"] == {
        "fieldManager": "re8ch-release/identity-access-openoauth-runtime",
        "resources": ["core/ConfigMap"],
        "objectNames": ["supabase-oauth-application-runtime-v2"],
        "allowClusterScoped": False,
        "requireExisting": False,
    }
    assert contract["spec"]["lifecycle"]["prune"] is False


def test_helper_guards_are_bound_to_reviewed_function_bodies():
    import hashlib
    config, job = yaml.safe_load_all((ROOT / 'clusters/re8ch/oauth-application-runtime.yaml').read_text())
    sql = config['data']['migration.sql']
    for name in ('active_oauth_org', 'can_manage_oauth_application'):
        definition = sql.split('create or replace function core.' + name)[1].split('\\endif')[0]
        assert hashlib.sha256(definition.split('$$')[1].encode()).hexdigest() in definition
        assert "has_function_privilege(current_user" in definition and "aclexplode" in definition
    assert 'ttlSecondsAfterFinished' not in job['spec']


def test_oauth_client_type_upgrade_matches_fresh_install():
    cluster = ROOT / "clusters/re8ch"
    baseline, _ = yaml.safe_load_all((cluster / "oauth-application-runtime.yaml").read_text())
    config, job = yaml.safe_load_all((cluster / "oauth-client-type.yaml").read_text())
    sql = config["data"]["migration.sql"]
    body = sql.removeprefix("begin;\n").removesuffix("\nnotify pgrst, 'reload schema';\ncommit;\n")
    assert body.startswith("create or replace function api.create_oauth_application(")
    assert body in baseline["data"]["migration.sql"]
    assert body.count("p_client_type::auth.oauth_client_type") == 1
    assert "v_id, v_hash, 'dynamic', p_client_type::auth.oauth_client_type," in body
    assert "p_client_uri, p_client_type, true," in body
    assert config["metadata"]["name"] == job["metadata"]["name"] == "supabase-oauth-client-type-v1"
    assert job["spec"]["template"]["spec"]["volumes"][0]["configMap"]["name"] == config["metadata"]["name"]

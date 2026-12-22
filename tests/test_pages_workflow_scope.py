from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
DEPLOY_PAGES_SHA = "d6db90164ac5ed86f2b6aed7e0febac5b3c0c03e"
STATIC_CONTEXT_PATHS = (
    "site/**",
    "README.md",
    "AGENTS.md",
    "docs/CROSS-ORG-CONTEXT.md",
    ".github/ISSUE_TEMPLATE/**",
    ".github/PULL_REQUEST_TEMPLATE.md",
    ".github/PROJECT_CONTEXT_TEMPLATE.md",
    ".github/workflows/pages.yml",
)


def test_pages_uses_verified_deploy_action_and_static_scope():
    workflow = (ROOT / ".github/workflows/pages.yml").read_text()

    assert f"actions/deploy-pages@{DEPLOY_PAGES_SHA}" in workflow
    assert 'paths: ["journal/**", "site/**", "api/**", "customers/**", "operations/customers/**", "operations/api/build_site.py", ".github/workflows/pages.yml"]' in workflow
    assert 'path: ${{ runner.temp }}/identity-pages' in workflow


def test_validation_runs_once_per_pr_head_with_required_api_jobs():
    workflow = (ROOT / ".github/workflows/validate.yml").read_text()
    events = workflow.split("permissions:", 1)[0]
    assert "pull_request:" in events
    assert "workflow_dispatch:" in events
    assert "push:" in events
    assert "branches: [main]" in events
    assert workflow.count("python -m pytest -q") == 1
    assert "if: github.event_name != 'pull_request'" in workflow
    assert workflow.count("needs.integrity.outputs.identity == 'true'") == 2
    assert "needs.integrity.outputs.billing == 'true'" in workflow
    assert not (ROOT / ".github/workflows/api-conformance.yml").exists()
    assert "schemathesis==4.29.1" in workflow
    assert "assert_contract_execution.py" in workflow


def test_runtime_reconcile_has_no_push_trigger():
    workflow = (ROOT / ".github/workflows/identity-access-reconcile.yml").read_text()
    event_block = workflow.split("permissions:", 1)[0]

    assert "schedule:" not in event_block
    assert "schedule:" in (ROOT / ".github/workflows/service-reconcile-schedule.yml").read_text()
    assert "workflow_dispatch:" in event_block
    assert "push:" not in event_block

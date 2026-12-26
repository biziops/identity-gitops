"""UserHub and Catalog write-operation manifest (biziops/identity-gitops#453)."""

import json
import re
from pathlib import Path

import jsonschema
import pytest
import yaml

ROOT = Path(__file__).resolve().parents[1]
MANIFEST = yaml.safe_load((ROOT / "contracts/userhub-operations.yaml").read_text(encoding="utf-8"))
SCHEMA = json.loads((ROOT / "contracts/userhub-operations.schema.json").read_text(encoding="utf-8"))
OPERATIONS = MANIFEST["operations"]
DESTRUCTIVE_VERBS = re.compile(r"\.(archive|delete|soft_delete|remove|revoke|transfer|suspend|unsubscribe|move)$")


def operation_ids(openapi_path: str) -> set[str]:
    document = yaml.safe_load((ROOT / openapi_path).read_text(encoding="utf-8"))
    return {
        operation["operationId"]
        for path in document.get("paths", {}).values()
        for method, operation in path.items()
        if isinstance(operation, dict) and "operationId" in operation
    }


def by_id(row_id: str) -> dict:
    return next(row for row in OPERATIONS if row["id"] == row_id)


def test_manifest_matches_schema():
    jsonschema.validate(MANIFEST, SCHEMA)


def test_operation_ids_are_unique():
    ids = [row["id"] for row in OPERATIONS]
    assert len(ids) == len(set(ids))


@pytest.mark.parametrize("row", [row for row in OPERATIONS if row["backend"]], ids=lambda row: row["id"])
def test_backing_operation_exists_in_named_openapi(row):
    assert row["backend"]["operation"] in operation_ids(row["backend"]["openapi"])


@pytest.mark.parametrize("row", OPERATIONS, ids=lambda row: row["id"])
def test_gap_rows_name_the_missing_contract_and_nothing_else(row):
    if row["class"] == "gap":
        assert row["backend"] is None and row.get("gap")
    else:
        assert row["backend"] is not None and "gap" not in row


@pytest.mark.parametrize("row", OPERATIONS, ids=lambda row: row["id"])
def test_charges_need_plan_and_independent_payer_consent(row):
    if row["billing_impact"] in ("creates_charges", "payer_change"):
        assert row["plan"] == "required"
        assert row.get("payer_consent") == "required"


@pytest.mark.parametrize("row", OPERATIONS, ids=lambda row: row["id"])
def test_destructive_operations_need_a_plan(row):
    if row["destructive"] or DESTRUCTIVE_VERBS.search(row["id"]):
        assert row["destructive"], f"{row['id']} reads as destructive but is not marked"
        assert row["plan"] == "required"


def test_member_removal_and_account_deletion_stay_distinct():
    removal, deletion = by_id("member.remove"), by_id("user.soft_delete")
    assert removal["backend"]["operation"] != deletion["backend"]["operation"]
    assert removal["resource"] == "membership"
    assert "every organization" in deletion["resource"]


def test_no_row_claims_acceptance_without_evidence():
    for row in OPERATIONS:
        assert row["acceptance"] == "pending" or row["acceptance"]["evidence"].startswith("https://github.com/")

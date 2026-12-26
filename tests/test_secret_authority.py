from pathlib import Path

import yaml


ROOT = Path(__file__).resolve().parents[1]


def test_identity_source_has_no_portable_secret_authority():
    documents = yaml.safe_load_all(
        (ROOT / "clusters/re8ch/supplier-runtime.yaml").read_text()
    )

    for document in documents:
        if not isinstance(document, dict):
            continue
        assert document.get("kind") != "Secret"
        assert "sops" not in document


def test_compiled_releases_have_no_secret_objects():
    for path in (ROOT / "releases").glob("*/resources.yaml"):
        for document in yaml.safe_load_all(path.read_text()):
            if isinstance(document, dict):
                assert document.get("kind") != "Secret", path


def test_reconcile_does_not_request_a_decryption_key():
    workflow = (ROOT / ".github/workflows/identity-access-reconcile.yml").read_text()

    assert "SOPS_AGE_KEY" not in workflow
    assert "Install pinned SOPS" not in workflow

import hashlib
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).parents[1]
sys.path.insert(0, str(ROOT / 'operations/api'))
import build_site  # noqa: E402
from build_site import pages  # noqa: E402

import pytest  # noqa: E402


def test_cross_org_context_and_pages_are_public_safe():
    context = json.loads((ROOT / "governance/cross-org-context.json").read_text())
    site = dict(pages())
    html = site["/"]
    assert context["repository"] == "biziops/identity-gitops"
    assert len(context["relatedRepositories"]) >= 3
    for value in ("canonical", "application/ld+json", "https://re8ch.com/", "Identity Wiki"):
        assert value in html
    for value in ("kubectl get", "Secret/data", "10.251.", "223.159."):
        assert value not in html


def test_every_language_has_the_whole_home_page():
    site = dict(pages())
    assert len(site) == 27
    for path, page in site.items():
        assert "{{" not in page, path
        assert f'<link rel="canonical" href="https://bzops.net{path}">' in page
        for name in ("home", "account", "apps", "usage", "connect", "apis", "deploy"):
            assert page.count(f'data-page="{name}"') == 1, (path, name)
        # Nothing may run before boot.js has taken a sign-in code out of the address.
        assert page.index("<script") == page.index('<script src="/boot.js')


def test_the_header_and_footer_are_our_own_files():
    shell = ROOT / "site/shell"
    record = json.loads((shell / "source.json").read_text())
    present = {str(path.relative_to(shell)) for path in shell.rglob("*") if path.is_file()}
    assert present == {*record["files"], "source.json"}
    for name, digest in record["files"].items():
        assert hashlib.sha256((shell / name).read_bytes()).hexdigest() == digest, name
    for path, page in pages():
        assert "brand-assets.re8ch.com" not in page, path
        for name in re.findall(r'(?:src|href|brand-logo)="/shell/([^"]+)"', page):
            assert name in record["files"], name


@pytest.mark.parametrize("rules, accepted", [
    ({"default": {"federation": ["re8ch", "*"]}, "usage": {"source": "re8ch"}}, ["re8ch"]),
    ({"default": {"federation": ["re8ch", "own"]}}, ["re8ch", "own"]),
    ({"default": {"source": "*"}}, None),
    ({"default": {"source": "nobody"}}, None),
    ({"default": {"federation": []}}, None),
    ({"default": {"source": "re8ch"}, "apis": {"source": "re8ch"}}, None),
    ({"default": {"source": "re8ch", "federation": ["re8ch"]}}, None),
])
def test_a_page_names_one_source_or_a_federation(tmp_path, monkeypatch, rules, accepted):
    (tmp_path / "site/src").mkdir(parents=True)
    (tmp_path / "site/src/sign-in.json").write_text(json.dumps({"providers": {
        "re8ch": {"name": "RE8CH", "domain": "auth.re8ch.com"},
        "own": {"name": "Own", "issuer": "https://id.example.org"}}, "pages": rules}))
    monkeypatch.setattr(build_site, "ROOT", tmp_path)
    if accepted is None:
        with pytest.raises(ValueError):
            build_site.sign_in()
    else:
        assert build_site.sign_in()["pages"]["usage"] == accepted


@pytest.mark.parametrize("manage, valid", [
    ({"security": "https://id.example.org/security"}, True),
    ({"security": "http://id.example.org/security"}, False),
    ({"other": "https://id.example.org/"}, False),
])
def test_account_pages_of_a_provider(tmp_path, monkeypatch, manage, valid):
    (tmp_path / "site/src").mkdir(parents=True)
    (tmp_path / "site/src/sign-in.json").write_text(json.dumps({"providers": {
        "own": {"name": "Own", "issuer": "https://id.example.org", "manage": manage}},
        "pages": {"default": {"source": "own"}}}))
    monkeypatch.setattr(build_site, "ROOT", tmp_path)
    if valid:
        assert build_site.sign_in()["providers"]["own"]["manage"] == manage
    else:
        with pytest.raises(ValueError):
            build_site.sign_in()

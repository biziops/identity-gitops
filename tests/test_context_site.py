import json
import sys
from pathlib import Path

ROOT = Path(__file__).parents[1]
sys.path.insert(0, str(ROOT / 'operations/api'))
from build_site import pages  # noqa: E402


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

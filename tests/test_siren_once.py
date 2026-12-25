import pytest
from operations.releases import siren_once as s


def prepare(monkeypatch, fail=None):
    for key, value in dict(GITHUB_RUN_ID="42", GITHUB_RUN_ATTEMPT="1", KUBE_API_SERVER=s.SERVER,
                           SIREN_STRIPE_RESTRICTED_KEY="rk_live_fixture",
                           SIREN_STRIPE_SIGNING_SECRET="whsec_first",
                           SIREN_USAGE_STRIPE_SIGNING_SECRET="whsec_second",
                           SIREN_PAYPAL_CLIENT_ID="fixture", SIREN_PAYPAL_CLIENT_SECRET="fixture-key").items():
        monkeypatch.setenv(key, value)
    monkeypatch.setattr(s, "oidc", lambda: "fixture")
    writes = []
    def call(token, path, body, patch=False):
        if patch:
            assert path.startswith("/api/v1/namespaces/payments/secrets/")
            name = path.split('?')[0].split('/')[-1]
            uid, version, keys = s.TARGETS[name]
            assert body[0] == dict(op="test", path="/metadata/uid", value=uid)
            assert body[1] == dict(op="test", path="/metadata/resourceVersion", value=version)
            assert body[2]["path"] == "/data" and set(body[2]["value"]) == set(keys)
            preview = "dryRun=All" in path
            assert all((s.base64.b64decode(x) == b"preview") == preview for x in body[2]["value"].values())
            writes.append((name,preview))
            return 409 if len(writes) == fail else 200
        if path.endswith("selfsubjectreviews"):
            return {"userInfo":{"username":"github-actions:release-executor-identity-access:42","uid":"42:1"}}
        assert body["spec"]["resourceAttributes"]["verb"] == "patch"
        return {"allowed": True}
    monkeypatch.setattr(s, "call", call)
    return writes


def test_delivery(monkeypatch, capsys):
    writes = prepare(monkeypatch)
    s.deliver()
    assert writes == [(n,preview) for preview in (True,False) for n in s.TARGETS]
    assert "fixture" not in capsys.readouterr().out


@pytest.mark.parametrize("index", [1,2,3,4])
def test_no_retry(monkeypatch,index):
    writes = prepare(monkeypatch,index)
    with pytest.raises(RuntimeError):
        s.deliver()
    assert len(writes) == index


@pytest.mark.parametrize("key,value", [("SIREN_STRIPE_RESTRICTED_KEY","rk_test_fixture"),
    ("GITHUB_RUN_ID","43"), ("GITHUB_RUN_ATTEMPT","2"), ("SIREN_PAYPAL_CLIENT_SECRET",""),
    ("KUBE_API_SERVER","https://invalid.example"), ("SIREN_STRIPE_SIGNING_SECRET","whsec_second")])
def test_reject(monkeypatch,key,value):
    writes = prepare(monkeypatch)
    monkeypatch.setenv(key,value)
    with pytest.raises(ValueError):
        s.deliver()
    assert not writes

import pytest
from operations.releases import version


@pytest.mark.parametrize("tag", ["auth-v1.1.0-rc1","auth-v01.2.3","v1.0.0","../payments-v1.0.0","auth-v1.2.3\n"])
def test_reject_tags(tag):
    with pytest.raises(ValueError):
        version.contract(tag)


def test_source_binding(monkeypatch):
    tag = 'payments-v1.2.3'
    path = version.contract(tag)
    assert path == 'contracts/identity-access-domain-payments.yaml'
    monkeypatch.setenv('GITHUB_REPOSITORY','biziops/identity-gitops')
    def probe(main, tagged, validated):
        answers = iter([main, tagged, validated])
        def api(*args):
            if '/commits/' in args[1]:
                assert args[1].endswith(('/refs/heads/main', '/refs/tags/' + tag))
            return next(answers)
        monkeypatch.setattr(version, 'gh', api)
        version.check(tag, 'abc', path)
    probe('abc','abc','success')
    for args in [('old','abc','success'), ('abc','old','success'), ('abc','abc','failure')]:
        with pytest.raises(ValueError):
            probe(*args)
    with pytest.raises(ValueError):
        version.check(tag, 'abc', version.contract('auth-v1.2.3'))

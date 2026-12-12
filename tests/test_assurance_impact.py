from operations.assurance.impact import BOTH, select


def test_conservative_impact():
    assert select(['product/preferences/stable.json']) == {'identity'}
    assert select(['docs/a.md', 'README.md']) == set()
    assert select(['functions/re8ch-auth-gateway/login.go']) == {'identity'}
    assert select(['functions/payment-registry-api/refund.go']) == {'billing'}
    assert select(['functions/commerce-api/api.go', 'functions/re8ch-auth-gateway/main.go']) == BOTH
    for shared in ['formal/assurance/Trace.lean', 'pkg/shared.go', 'sql/new.sql', 'unknown']:
        assert select([shared]) == BOTH

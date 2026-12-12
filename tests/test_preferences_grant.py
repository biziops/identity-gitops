from operations.subscription.release import CATALOG, authorize, SCOPE
import pytest


def ticket():
    return dict(scope=SCOPE, channel='stable', issuer='biziops', template='known',
                choices=CATALOG, serial=2, expires=200)


def test_scope():
    grant = dict(ticket(), enabled=True, expires=250, features=list(CATALOG))
    authorize(grant, ticket(), 100, 1)
    for wrong in (dict(scope='billing'), dict(issuer='foreign'), dict(channel='edge'),
                  dict(template='other'), dict(serial=1), dict(expires=100),
                  dict(choices={'theme':['sql']}), dict(extra='delegate')):
        with pytest.raises(ValueError):
            authorize(grant, dict(ticket(), **wrong), 100, 1)
    for restriction in (dict(enabled=False), dict(expires=99), dict(features=['theme'])):
        with pytest.raises(ValueError):
            authorize(dict(grant,**restriction),ticket(),100,1)


def test_high_contrast_needs_customer_delegation():
    from operations.subscription.release import CONTRAST
    grant = dict(ticket(), enabled=True, expires=250, features=list(CATALOG))
    payload = dict(ticket(), choices=dict(CATALOG, theme=CONTRAST))
    with pytest.raises(ValueError, match='not delegated'):
        authorize(grant, payload, 100, 1)
    grant['features'].append('theme.high-contrast')
    authorize(grant, payload, 100, 1)
    with pytest.raises(ValueError):
        authorize(grant, dict(payload, choices=dict(CATALOG, theme=['unreviewed'])), 100, 1)

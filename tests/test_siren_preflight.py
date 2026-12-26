from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parents[1]
PROPOSAL = ROOT / 'installations/siren-commerce-v1'


def test_siren_preflight_is_read_only_and_access_is_detached():
    cm, job = yaml.safe_load_all((PROPOSAL / 'preflight.yaml').read_text())
    for obj in (cm, job):
        assert obj['metadata']['namespace'] == 'supabase-pg-re8ch'
        assert obj['metadata']['name'] == 'billing-siren-preflight-v1'
    assert cm['immutable']
    sql = cm['data']['preflight.sql']
    assert sql.startswith('begin isolation level repeatable read read only;')
    assert sql.endswith('rollback;\n')
    assert not any(x in sql.lower() for x in ('pg_authid', 'rolpassword', 'pg_read_file', 'copy ', 'execute ', 'select *'))
    pod = job['spec']['template']['spec']
    ref = list(yaml.safe_load_all((ROOT / 'clusters/re8ch/eighti-subscription.yaml').read_text()))[1]
    expected = ref['spec']['template']['spec']
    assert not pod['automountServiceAccountToken']
    assert pod['serviceAccountName'] == expected['serviceAccountName']
    assert pod['volumes'][0]['configMap']['name'] == cm['metadata']['name']
    container, = pod['containers']
    source, = expected['containers']
    assert container['image'] == source['image']
    assert container['env'][:-1] == source['env']
    assert 'default_transaction_read_only=on' in container['env'][-1]['value']
    assert container['command'] == ['psql']
    assert container['args'] == ['-X', '-qAt', '-w', '-v', 'ON_ERROR_STOP=1', '-f', '/sql/preflight.sql']
    assert yaml.safe_load((PROPOSAL / 'kustomization.yaml').read_text())['resources'] == ['preflight.yaml']
    assert cm['metadata']['name'] not in (ROOT / 'operations/releases/domain-access.yaml').read_text()


def test_unbound_grants_are_exact_and_separable():
    roles = list(yaml.safe_load_all((PROPOSAL / 'access-proposal.yaml').read_text()))
    assert len(roles) == 2
    for role, phase in zip(roles, ('preflight', 'migration')):
        name = f'billing-siren-{phase}-v1'
        assert role['kind'] == 'Role'
        assert role['metadata'] == {'namespace': 'supabase-pg-re8ch', 'name': name}
        assert role['rules'] == [
            {'apiGroups': [group], 'resources': [resource], 'verbs': ['get', 'patch'], 'resourceNames': [name]}
            for group, resource in [('batch', 'jobs'), ('', 'configmaps')]
        ]

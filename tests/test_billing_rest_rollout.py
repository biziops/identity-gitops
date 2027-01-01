from pathlib import Path

import yaml


def test_billing_rest_can_wait_for_new_ready_replica():
    root = Path(__file__).resolve().parents[1]
    path = root / 'releases/identity-access-domain-supabase-billing/resources.yaml'
    objects = {(d['kind'], d['metadata']['name']): d['spec']
               for d in yaml.safe_load_all(path.read_text())
               if d and d['kind'] in ('Deployment', 'Service')}
    for name, service in (
        ('billing-invocation-rest', 'supabase-billing-rest-rw'),
        ('supabase-billing-rest-ro', 'supabase-billing-rest-ro'),
        ('supabase-billing-rest-rw', 'supabase-billing-rest'),
    ):
        deployment = objects['Deployment', name]
        assert deployment['strategy'] == {
            'type': 'RollingUpdate',
            'rollingUpdate': {'maxUnavailable': 0, 'maxSurge': 1},
        }
        template = deployment['template']
        selector = objects['Service', service]['selector']
        assert selector and selector.items() <= template['metadata']['labels'].items()
        pod = template['spec']
        assert not pod.get('hostNetwork')
        assert not any({'persistentVolumeClaim', 'hostPath', 'nfs'} & v.keys()
                       for v in pod.get('volumes', []))
        container, = pod['containers']
        assert not any(port.get('hostPort') for port in container['ports'])
        assert container['readinessProbe']['httpGet']['path'] == '/ready'

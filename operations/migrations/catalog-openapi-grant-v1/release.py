"""Restore the single projection permission specified by catalog-openapi-v1."""
import hashlib
from pathlib import Path
import yaml

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]


def render():
    original = (HERE.parent / 'catalog-openapi-v1/migration.sql').read_text()
    body = original.split('function bifurcate_api.active_openapi_operations(org text)', 1)[1]
    digest = hashlib.sha256(body.split('as $$', 1)[1].split('$$;', 1)[0].encode()).hexdigest()
    return (HERE / 'install.sql').read_text().replace('@SOURCE@', digest)


if __name__ == '__main__':
    cluster = ROOT / 'clusters/re8ch'
    cm, job = yaml.safe_load_all((cluster / 'catalog-migration.yaml').read_text())
    name = 'billing-catalog-openapi-grant-v1'
    for obj in (cm, job):
        obj['metadata']['name'] = name
    job['spec']['template']['spec']['volumes'][0]['configMap']['name'] = name
    cm['data']['migration.sql'] = render()
    (cluster / 'catalog-openapi-grant.yaml').write_text(yaml.safe_dump_all([cm, job], sort_keys=False))

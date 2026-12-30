"""Install a pinned product migration through the existing Billing supplier Job."""
import hashlib
from pathlib import Path
import yaml

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]


def render():
    # 8iops/agent-gitops@d0b7c0c2e7b7b94a100ead58b5c5ab6f5c4c4747 runtime/8i/migrations
    source = (HERE / '011_hive_origin.sql').read_bytes()
    if hashlib.sha256(source).hexdigest() != '309feef9283680d3db06ad6b7ac53c0c7dbc116112cf3cdea4fdfe501884ce35':
        raise ValueError('Unreviewed product migration')
    body = source.decode().split('BEGIN;\n',1)[1].removesuffix('COMMIT;\n')
    return (HERE / 'install.sql').read_text().replace('@migration@', body)


if __name__ == '__main__':
    cluster = ROOT / 'clusters/re8ch'
    cm, job = yaml.safe_load_all((cluster / 'catalog-migration.yaml').read_text())
    name = 'billing-eighti-hive-v2'
    for obj in (cm, job):
        obj['metadata']['name'] = name
    job['spec']['template']['spec']['volumes'][0]['configMap']['name'] = name
    cm['data']['migration.sql'] = render()
    (cluster / 'eighti-hive.yaml').write_text(yaml.safe_dump_all([cm, job], sort_keys=False))

"""Install a pinned product migration through the existing Billing supplier Job."""
import hashlib
from pathlib import Path
import yaml

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]


def render():
    # 8iops/agent-gitops@bdf167d6ae725ba255ef731ad68f5ba31a54170b runtime/8i/migrations
    source = (HERE / '006_inbox.sql').read_bytes()
    if hashlib.sha256(source).hexdigest() != 'c55ac820aca3d01ce83fb0293b9f48ba0d8fbe1b393cda0559bb1a3d7ee7c2e6':
        raise ValueError('Unreviewed product migration')
    body = source.decode().split('BEGIN;\n',1)[1].removesuffix('COMMIT;\n')
    return (HERE / 'install.sql').read_text().replace('@migration@', body)


if __name__ == '__main__':
    cluster = ROOT / 'clusters/re8ch'
    cm, job = yaml.safe_load_all((cluster / 'catalog-migration.yaml').read_text())
    name = 'billing-eighti-inbox-v1'
    for obj in (cm, job):
        obj['metadata']['name'] = name
    job['spec']['template']['spec']['volumes'][0]['configMap']['name'] = name
    cm['data']['migration.sql'] = render()
    (cluster / 'eighti-inbox.yaml').write_text(yaml.safe_dump_all([cm, job], sort_keys=False))

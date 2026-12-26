"""Install a pinned product migration through the existing Billing supplier Job."""
import hashlib
from pathlib import Path
import yaml

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]


def render():
    # 8iops/agent-gitops@18185f5c9673e4aa1ee163a609f74bb2f67822a5 runtime/8i/migrations
    source = (HERE / '007_delegated_reads.sql').read_bytes()
    if hashlib.sha256(source).hexdigest() != '48e637e6714b77b2b1507d0f687c3af8e18bac36ca908fac2def2bd90289567a':
        raise ValueError('Unreviewed product migration')
    body = source.decode().removeprefix('BEGIN;\n').removesuffix('COMMIT;\n')
    return (HERE / 'install.sql').read_text().replace('@migration@', body)


if __name__ == '__main__':
    cluster = ROOT / 'clusters/re8ch'
    cm, job = yaml.safe_load_all((cluster / 'catalog-migration.yaml').read_text())
    name = 'billing-eighti-read-v1'
    for obj in (cm, job):
        obj['metadata']['name'] = name
    job['spec']['template']['spec']['volumes'][0]['configMap']['name'] = name
    cm['data']['migration.sql'] = render()
    (cluster / 'eighti-read.yaml').write_text(yaml.safe_dump_all([cm, job], sort_keys=False))

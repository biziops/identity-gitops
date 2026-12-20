"""Compose one atomic, non-activating supplier installation from reviewed SQL."""
from pathlib import Path
import yaml

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]


def render():
    docs = HERE.parent / 'catalog-publication-v1'
    return ((HERE / 'stage.sql').read_text()
            .replace('@HOST@', '11ed99fa27956f04891c3e2c3fb4d506d3ab1a97e87a5441fa1ab326e26a5433')
            .replace('@DIRECTORY@', (docs / 'directory.json').read_text().strip())
            .replace('@CATALOG@', (docs / 'tool-catalog.json').read_text().strip()))


if __name__ == '__main__':
    cluster = ROOT / 'clusters/re8ch'
    cm, job = yaml.safe_load_all((cluster / 'catalog-migration.yaml').read_text())
    name = 'billing-eighti-resolver-v1'
    for obj in (cm, job):
        obj['metadata']['name'] = name
    job['spec']['template']['spec']['volumes'][0]['configMap']['name'] = name
    cm['data']['migration.sql'] = render()
    (cluster / 'eighti-resolver.yaml').write_text(yaml.safe_dump_all([cm, job], sort_keys=False))

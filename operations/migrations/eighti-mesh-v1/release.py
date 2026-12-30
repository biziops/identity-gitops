"""Reconcile reviewed peers through the existing Billing supplier Job."""
from pathlib import Path
import yaml

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]


def render():
    return (HERE / 'install.sql').read_text()


if __name__ == '__main__':
    cluster = ROOT / 'clusters/re8ch'
    cm, job = yaml.safe_load_all((cluster / 'catalog-migration.yaml').read_text())
    name = 'billing-eighti-mesh-v1'
    for obj in (cm, job):
        obj['metadata']['name'] = name
    job['spec']['template']['spec']['volumes'][0]['configMap']['name'] = name
    cm['data']['migration.sql'] = render()
    job['kind'] = 'CronJob'
    job['spec'] = {
        'schedule': '*/5 * * * *', 'concurrencyPolicy': 'Forbid',
        'successfulJobsHistoryLimit': 2, 'failedJobsHistoryLimit': 2,
        'startingDeadlineSeconds': 120, 'jobTemplate': {'spec': job['spec']},
    }
    (cluster / 'eighti-mesh.yaml').write_text(yaml.safe_dump_all([cm, job], sort_keys=False))

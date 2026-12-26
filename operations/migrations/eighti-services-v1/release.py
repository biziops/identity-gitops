"""Compose one atomic, non-activating supplier installation from reviewed SQL."""
from pathlib import Path
import hashlib
import re
import yaml

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]


def body(path):
    sql = path.read_text()
    prefix = "begin transaction isolation level serializable;\nset local lock_timeout='3s';\nset local role re8ch_billing_owner;\n"
    _, marker, blocks = sql.partition(prefix)
    if not marker or not blocks.endswith('commit;\n'):
        raise ValueError('Unexpected transaction wrapper')
    return blocks.removesuffix('commit;\n')


def render():
    interface = (ROOT / 'sql/109_billing_service_interfaces.sql').read_text()
    hashes = [hashlib.sha256(s.encode()).hexdigest() for s in re.findall(r'as \$\$(.*?)\$\$;', interface, re.S)]
    if len(hashes) != 3:
        raise ValueError('Expected exactly three interface functions')
    sql = (HERE / 'install.sql').read_text()
    for name, digest in zip(['valid', 'setter', 'listing'], hashes):
        sql = sql.replace('@' + name + '@', digest)
    registration = body(ROOT / 'sql/111_billing_eighti_services.sql')
    entries = registration.split('for entry in select * from (values\n', 1)[1].split('  ) as services', 1)[0]
    return sql.replace('@entries@', entries.rstrip()).replace('@tariff@', body(HERE / 'tariff.sql').rstrip())


if __name__ == '__main__':
    cluster = ROOT / 'clusters/re8ch'
    cm, job = yaml.safe_load_all((cluster / 'catalog-migration.yaml').read_text())
    name = 'billing-eighti-services-v1'
    for obj in (cm, job):
        obj['metadata']['name'] = name
    job['spec']['template']['spec']['volumes'][0]['configMap']['name'] = name
    cm['data']['migration.sql'] = render()
    (cluster / 'eighti-services.yaml').write_text(yaml.safe_dump_all([cm, job], sort_keys=False))

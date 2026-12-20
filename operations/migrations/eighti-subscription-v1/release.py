"""Package SQL 112 only, pinned to the reviewed Billing model source."""
import hashlib
import json
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parents[3]


def render():
    path = 'sql/112_billing_eighti_subscriptions.sql'
    source = (ROOT / path).read_bytes()
    model = json.loads((ROOT / 'contracts/billing-model.json').read_text())
    if hashlib.sha256(source).hexdigest() != model['structuralSources'][path]:
        raise ValueError('Unreviewed subscription migration')
    return """do $$begin
 if current_database()<>'re8ch_billing' or current_user<>'supabase_admin' or pg_is_in_recovery()
 then raise exception 'unexpected subscription target'; end if;
end$$;
""" + source.decode()


if __name__ == '__main__':
    cluster = ROOT / 'clusters/re8ch'
    cm, job = yaml.safe_load_all((cluster / 'catalog-migration.yaml').read_text())
    name = 'billing-eighti-subscription-v1'
    for obj in (cm, job):
        obj['metadata']['name'] = name
    job['spec']['template']['spec']['volumes'][0]['configMap']['name'] = name
    cm['data']['migration.sql'] = render()
    (cluster / 'eighti-subscription.yaml').write_text(yaml.safe_dump_all([cm, job], sort_keys=False))

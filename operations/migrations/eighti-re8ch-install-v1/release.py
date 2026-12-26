"""Render isolated pending installation or gated projection. Never marks anything Ready."""
from pathlib import Path
import argparse
import hashlib

HERE = Path(__file__).resolve().parent


def source(directory, name='migration.sql'):
    text = (HERE.parent / directory / name).read_text()
    if directory == 'eighti-re8ch-preflight-v1' and hashlib.sha256(text.encode()).hexdigest() != (
            '831046498b82434482e5c0f7512cf3b5b7d3183d22813cc92a57d4d70454e47a'):
        raise ValueError('review predicate extraction after preflight changes')
    return text


def prerequisites(stage):
    preflight = source('eighti-re8ch-preflight-v1', 'preflight.sql')
    audience = source('eighti-re8ch-audience-v1', 'audience.sql')
    if hashlib.sha256(audience.encode()).hexdigest() != (
            'dcb15c07298a86859a7eac10bf334276e2d0c1fe89e24620df4fbf6e6d369827'):
        raise ValueError('review the audited audience decision before rendering')
    identity = audience[:audience.index(r'\connect re8ch_billing')]
    facts = preflight[preflight.index('with expected'):preflight.index('select jsonb_agg')]
    approval = audience[audience.index(', authority as ('):audience.index('), batch as (')] + ')'
    # The confirmation transaction requires the exact existing pair below.
    if stage == 'ready':
        approval = approval.replace('and f.not_installed', 'and not f.not_installed')
    return identity, facts + approval


def render_pending():
    identity, facts = prerequisites('pending')
    return (HERE / 'pending.sql').read_text().replace('@identity@', identity).replace('@facts@', facts)


def render_projection():
    import runpy
    direct = runpy.run_path(str(HERE.parent / 'catalog-direct-v1/release.py'))['render']()
    api = direct[direct.index('create or replace function bifurcate_api.active_openapi_operations'):]
    reader = source('eighti-read-v1', 'install.sql')
    reader = reader[reader.index('CREATE FUNCTION'):].replace('CREATE FUNCTION', 'CREATE OR REPLACE FUNCTION', 1)
    resolver = source('catalog-invocation-v1')
    resolver = resolver[resolver.index('create or replace function'):]
    guards = []
    for signature, script, owner in [
        ('active_openapi_operations(text)', api, 're8ch_catalog_owner'),
        ('eighti_read_grants()', reader, 're8ch_catalog_owner'),
        ('resolve_tool_invocation(text,text)', resolver, 're8ch_billing_migrator'),
    ]:
        digest = hashlib.sha256(script.split('$$')[1].encode()).hexdigest()
        guards.append(f""" if not exists(select from pg_proc where oid='bifurcate_api.{signature}'::regprocedure
    and proowner='{owner}'::regrole and prosecdef and encode(sha256(convert_to(prosrc,'UTF8')),'hex')='{digest}')
 then raise exception 'unexpected {signature}'; end if;""")
    pf = source('eighti-re8ch-preflight-v1', 'preflight.sql')
    products = pf[pf.index('with expected'):pf.index('), proof as')]
    # Retain the live issuer/revision/resolver proof. Seller membership belongs
    # to the paired identity check at installation, never to a caller-supplied role.
    proof = pf[pf.index(' from product e join billing.services'):pf.index('   and b.provider_audience')]
    proof = '\n'.join(line for line in proof.splitlines() if 'active_openapi_operations' not in line and ":'sellers'" not in line)
    subs = pf[pf.index('  (select count(*)=1 from billing.subscriptions'):pf.index(' as no_pending,')] + ' as no_pending'
    native = api.split('$$')[1].strip().removesuffix(';')
    grants = reader.split('$$')[1]
    bindings = ','.join("'toolbind_" + hashlib.sha256(
        f'eighti-re8ch-install-v1:re8ch:8iops/{s}.v1'.encode()).hexdigest()[:32] + "'"
        for s in ('agent-runtime','tool-catalog'))
    out = (HERE / 'projection.sql').read_text()
    for name, value in {
        'guards': '\n'.join(guards), 'products': products, 'source': proof, 'subscriptions': subs,
        'openapi_header': api.split('$$')[0] + '$$', 'native': native,
        'owner': native.replace('b.active_org_ref=org', "b.active_org_ref='8iops' and org='re8ch'"),
        'read_header': reader.split('$$')[0] + '$$', 'original_grants': grants,
        'consumer_grants': grants.replace("'8iops'::text", "'re8ch'::text").replace("operations('8iops')", "operations('re8ch')"),
        'resolver': resolver.split('$$;')[0].strip().removesuffix(';'), 'bindings': bindings,
    }.items():
        out = out.replace(f'@{name}@', value)
    return out


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('action', choices=['pending', 'projection'])
    print(render_pending() if parser.parse_args().action == 'pending' else render_projection())

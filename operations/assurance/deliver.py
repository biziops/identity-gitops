"""Owner-operated delivery of one reviewed Re8ch contract and its isolated recheck."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys
import tempfile
from datetime import datetime, timezone

from impact import BOTH, changed, select

REPO = 'biziops/identity-gitops'
FIXTURE = 'operations/billing-acceptance/'
TRACE = 'formal/assurance/traces.json'


def output(*cmd):
    return subprocess.check_output(cmd, text=True).strip()


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def api(path):
    return json.loads(output('gh', 'api', f'repos/{REPO}/{path}'))


def dispatch(service, revision, publish):
    release = 'identity-access-domain-supabase-' + service
    if publish:
        workflow = 'static-release.yml'
        fields = ['contract=contracts/' + release + '.yaml', 'mode=publish', 'execute=true']
    else:
        workflow = 'identity-access-reconcile.yml'
        fields = ['release_id=' + release]
    url = output('gh', 'workflow', 'run', workflow, '-R', REPO, '--ref', 'main',
                 *[arg for field in fields for arg in ('-f', field)])
    match = re.search(r'/actions/runs/(\d+)', url)
    require(match, 'No exact workflow run returned; inspect dispatch before retrying')
    run = match[1]
    print('Delivery run', run, file=sys.stderr, flush=True)
    subprocess.run(['gh', 'run', 'watch', run, '-R', REPO, '--exit-status', '--interval', '8'],
                   stdout=subprocess.DEVNULL, check=True)
    info = api('actions/runs/' + run)
    require(info['head_sha'] == revision and info['conclusion'] == 'success', 'revision mismatch')
    jobs = api(f'actions/runs/{run}/jobs')['jobs']
    require(any(job['conclusion'] == 'success' and
                any(step['name'] == 'Observe runtime health (read-only)' and step['conclusion'] == 'success'
                    for step in job['steps']) for job in jobs), 'missing runtime observation')
    return run


def probe(service, revision, cfg):
    script = FIXTURE + 'benchmark_' + service + '.py'
    files = [script, TRACE, FIXTURE + 'native_fixture.py']
    if service == 'billing':
        files += [FIXTURE + 'native_scenarios.py', 'sql/081_billing_gnucash_schema.sql']
        flags = ['--assets', cfg['assets'], '--source-database', cfg['source_database'],
                 '--billing-sha256', cfg['billing_sha256'], '--postgrest-sha256', cfg['postgrest_sha256']]
    else:
        flags = ['--profile', cfg['profile']]
    command = shlex.join(['env', 'KUBECONFIG=' + cfg['kubeconfig'], 'python3',
                          script, '--traces', TRACE, *flags])
    # Only reviewed blobs from the pinned main commit enter the private temporary directory.
    archive = subprocess.check_output(['git', 'archive', revision, '--', *files])
    remote = """set -eu
umask 077
work=$(mktemp -d /var/tmp/assurance.XXXXXXXX)
trap 'rm -rf -- "$work"' EXIT
cd "$work"
tar -xf -
""" + command
    response = subprocess.check_output(['ssh', '-o', 'BatchMode=yes', '--', cfg['host'],
                                        'sudo -n sh -c ' + shlex.quote(remote)], input=archive)
    verdict = json.loads(response)
    require(verdict.get('cleanup_verified') is True, 'unverified cleanup')
    if service == 'billing':
        require(verdict['lean_match'] and verdict['reconciled'] and not verdict['external_cash']
                and verdict['binary_sha256'] == cfg['billing_sha256'], 'billing binary or trace mismatch')
    else:
        require(verdict['identity'] == json.loads(Path(TRACE).read_text())[service], 'identity mismatch')
    return hashlib.sha256(archive).hexdigest()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('service', choices=sorted(BOTH))
    parser.add_argument('mode', choices=['hot', 'reconcile', 'publish'])
    parser.add_argument('--installation', type=Path, required=True)
    parser.add_argument('--base', required=True, help='previously reviewed commit')
    args = parser.parse_args()
    cfg = json.loads(args.installation.read_text())
    service = args.service
    revision = output('git', 'rev-parse', 'HEAD')
    require(re.fullmatch('[0-9a-f]{40}', args.base), 'base must be a full commit hash')
    subprocess.run(['git', 'merge-base', '--is-ancestor', args.base, revision], check=True)
    require(not output('git', 'status', '--porcelain', '--untracked-files=no'), 'dirty checkout')
    commit = api('commits/main')
    require(commit['sha'] == revision and commit['commit']['verification']['verified'], 'need signed main')
    delta = changed(args.base, revision)
    prefix = 'releases/identity-access-domain-supabase-' + service + '/'
    if args.mode == 'publish':
        require(any(p.startswith(prefix) for p in delta), 'no changed flat bundle')
    if args.mode != 'hot':
        require(service in select(delta), 'service not affected')
        require(not (args.mode == 'reconcile' and any(p.startswith(prefix) for p in delta)),
                'changed bundle needs explicit publish')
        checks = api(f'commits/{revision}/check-runs?per_page=100')['check_runs']
        names = ['integrity', 'accounting-model', 'render', 'contracts']
        names += ['billing-api-contract'] if service == 'billing' else [
            'identity-api-contract', 'identity-api-disposable-integration']
        for name in names:
            latest = next((x for x in checks if x['name'] == name and x['app']['slug'] == 'github-actions'), {})
            require(latest.get('conclusion') == 'success', 'missing source evidence: ' + name)
    subprocess.run([sys.executable, 'formal/assurance/check.py'], check=True)
    run = None if args.mode == 'hot' else dispatch(service, revision, args.mode == 'publish')
    digest = probe(service, revision, cfg)
    receipt = dict(service=service, mode=args.mode, revision=revision, run=run,
                   probe=digest, checked=datetime.now(timezone.utc).isoformat())
    directory = args.installation.resolve().parent
    target = directory / (service + ('.hot.json' if run is None else '.accepted.json'))
    with tempfile.NamedTemporaryFile('w', dir=directory, delete=False) as f:
        json.dump(receipt, f)
    os.replace(f.name, target)
    print(json.dumps(receipt))


if __name__ == '__main__':
    main()

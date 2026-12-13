"""Owner-operated delivery of one reviewed Re8ch contract and its live recheck."""
import argparse
import json
from pathlib import Path
import re
import shlex
import subprocess
import sys

from impact import BOTH, changed, select

REPO = 'biziops/identity-gitops'



def output(*cmd):
    return subprocess.check_output(cmd, text=True).strip()


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def api(path):
    return json.loads(output('gh', 'api', f'repos/{REPO}/{path}'))


def dispatch(service, revision, publish):
    release = ('identity-access-domain-observability-ai' if service == 'bifurcate'
               else 'identity-access-domain-supabase-' + service)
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
    # Customer-installed operators pin the executable. Never stream root code from main.
    command = shlex.join(['sudo','-n','env','KUBECONFIG='+cfg['kubeconfig'],
                          'python3','-EsB','/etc/biziops-live/runner.py',service,'--force'])
    response = output('ssh','-o','BatchMode=yes','--',cfg['host'],command)
    require(response.splitlines()[-1] == 'accepted '+service, 'missing independent acceptance')
    if service in ('billing', 'bifurcate'):
        command = shlex.join(['sudo', '-n', 'python3', '-EsB', '/etc/biziops-live/native_rpc.py'])
        native = output('ssh', '-o', 'BatchMode=yes', '--', cfg['host'], command)
        require(native.splitlines()[-1] == 'accepted 11 native RPCs, denials, replay, balanced cleanup',
                'missing split database acceptance')

    if service == 'billing':
        command = shlex.join(['sudo', '-n', 'python3', '-EsB', '/etc/biziops-live/treasury.py'])
        receipt = output('ssh', '-o', 'BatchMode=yes', '--', cfg['host'], command)
        require(receipt.splitlines()[-1] == 'accepted organization books, internal FX, pools and usage',
                'missing native treasury acceptance')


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
    prefix = ('releases/identity-access-domain-observability-ai/' if service == 'bifurcate'
              else 'releases/identity-access-domain-supabase-' + service + '/')
    if args.mode == 'publish':
        require(any(p.startswith(prefix) for p in delta), 'no changed flat bundle')
    if args.mode != 'hot':
        require(service in select(delta), 'service not affected')
        require(not (args.mode == 'reconcile' and any(p.startswith(prefix) for p in delta)),
                'changed bundle needs explicit publish')
        checks = api(f'commits/{revision}/check-runs?per_page=100')['check_runs']
        names = ['integrity', 'accounting-model', 'render', 'contracts']
        names += ['billing-api-contract'] if service in ('billing','bifurcate') else [
            'identity-api-contract', 'identity-api-disposable-integration']
        for name in names:
            latest = next((x for x in checks if x['name'] == name and x['app']['slug'] == 'github-actions'), {})
            require(latest.get('conclusion') == 'success', 'missing source evidence: ' + name)
    subprocess.run([sys.executable, 'formal/assurance/check.py'], check=True)
    run = None if args.mode == 'hot' else dispatch(service, revision, args.mode == 'publish')
    probe(service, revision, cfg)
    print(json.dumps(dict(service=service, mode=args.mode, revision=revision, run=run,
                          evidence='customer PostgreSQL')))


if __name__ == '__main__':
    main()

"""Map a stable service tag to exactly one reviewed production contract."""
import json
import os
import re
import subprocess


def contract(tag):
    match = re.fullmatch(r'(auth|supabase-identity|supabase-billing|payments|observability-ai)-v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)', tag)
    if not match:
        raise ValueError('expected <service>-vMAJOR.MINOR.PATCH')
    return f'contracts/identity-access-domain-{match[1]}.yaml'


def gh(*args):
    return subprocess.check_output(['gh', *args], text=True).strip()


def check(tag, sha, expected):
    if contract(tag) != expected:
        raise ValueError('release contract mismatch')
    repo = os.environ['GITHUB_REPOSITORY']
    for ref in ('refs/heads/main', 'refs/tags/' + tag):
        if gh('api', f'repos/{repo}/commits/{ref}', '--jq', '.sha') != sha:
            raise ValueError('release must point to current reviewed main')
    result = gh('api', f'repos/{repo}/actions/workflows/validate.yml/runs?branch=main&event=push&head_sha={sha}', '--jq', '.workflow_runs[0].conclusion')
    if result != 'success':
        raise ValueError('main validation not successful, retry after validation')


if __name__ == '__main__':
    tag = os.environ['VERSION_TAG']
    path = contract(tag)
    check(tag, os.environ['GITHUB_SHA'], os.environ.get('CONTRACT', path))
    if os.environ.get('GITHUB_EVENT_NAME') == 'push':
        # A release created by the UI can also produce a tag push.
        if gh('api', 'repos/{owner}/{repo}/releases', '--paginate', '--jq',
              f'.[]|select(.tag_name=="{tag}")|.id'):
            raise SystemExit(0)
        gh('release', 'create', tag, '--verify-tag', '--generate-notes')
    release = json.loads(gh('release','view',tag,'--json','isDraft,isPrerelease,assets'))
    if release['isDraft'] or release['isPrerelease']:
        raise ValueError('only published stable releases are installable')
    if any(a['name']=='bundle.json' for a in release['assets']):
        raise SystemExit('version already packaged, reuse the signed digest')
    if os.environ['GITHUB_EVENT_NAME'] in ('push','release'):
        print(gh('workflow','run','static-release.yml','--ref','main','-f','contract='+path,
                 '-f','version_tag='+tag,'-f','mode=publish','-f','execute=true'))

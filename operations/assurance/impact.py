"""Conservative selection. Never accept a caller-provided path list in CI."""
import os
import subprocess

BOTH = {'identity', 'billing', 'bifurcate'}


def select(paths):
    selected = set()
    for path in paths:
        if path == 'README.md' or path.startswith(('docs/', 'site/')):
            continue
        if path.startswith(('hotcheck/bifurcate', 'releases/identity-access-domain-observability-ai/')):
            selected.add('bifurcate')
        elif path.startswith(('hotcheck/session', 'hotcheck/preferences', 'product/preferences/', 'api/preferences/', 'operations/subscription/',
                            'functions/re8ch-auth-gateway/', 'operations/live/session',
                            'releases/identity-access-domain-supabase-identity/')):
            selected.add('identity')
        elif path.startswith(('functions/payment-registry-api/', 'functions/commerce-api/',
                              'hotcheck/billing',
                              'releases/identity-access-domain-supabase-billing/')):
            selected.add('billing')
        else:
            return BOTH.copy()
    return selected


def changed(base, head):
    # Deletions and both ends of a move count.
    return subprocess.check_output(['git', 'diff', '--no-renames', '--name-only', '-z',
                                    base, head, '--']).decode().split('\0')[:-1]


if __name__ == '__main__':
    before = os.getenv('BEFORE')
    try:
        result = select(changed(before, 'HEAD')) if before else BOTH
    except subprocess.CalledProcessError:
        result = BOTH
    for service in sorted(BOTH):
        active = service in result or (service == 'billing' and 'bifurcate' in result)
        print(f'{service}={str(active).lower()}')
    print(f'active={str(bool(result)).lower()}')

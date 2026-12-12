"""Conservative selection. Never accept a caller-provided path list in CI."""
import os
import subprocess

BOTH = {'identity', 'billing'}


def select(paths):
    selected = set()
    for path in paths:
        if path == 'README.md' or path.startswith(('docs/', 'site/')):
            continue
        if path.startswith(('tools/hotcheck', 'hotcheck/', 'product/preferences/', 'api/preferences/', 'operations/subscription/',
                            'functions/re8ch-auth-gateway/', 'operations/billing-acceptance/benchmark_identity.py',
                            'releases/identity-access-domain-supabase-identity/')):
            selected.add('identity')
        elif path.startswith(('functions/payment-registry-api/', 'functions/commerce-api/',
                              'operations/billing-acceptance/benchmark_billing.py',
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
        print(f'{service}={str(service in result).lower()}')
    print(f'active={str(bool(result)).lower()}')

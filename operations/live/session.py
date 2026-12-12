"""Provision only the disposable user. The Go process receives ordinary credentials only."""
from contextlib import contextmanager
import json
from pathlib import Path
from uuid import UUID

from native_fixture import Identity, request


@contextmanager
def provision(profile, directory):
    root = Path(directory)
    docs = {kind: (root / f'session.{kind.lower()}.yaml').read_text()
            for kind in ('OpenAPI', 'Arazzo')}
    trace = json.loads((root / 'traces.json').read_text())['identity']
    account = Identity(profile)
    try:
        status, data = request('POST', account.url + '/admin/users',
                               {'email': account.email, 'password': account.password, 'email_confirm': True},
                               {'Authorization': 'Bearer ' + account.admin, 'apikey': account.admin})
        if status not in (200, 201):
            raise RuntimeError('ordinary account creation failed')
        account.user = str(UUID(data['id']))
        yield dict(URL=account.url, APIKey=account.anon, Email=account.email,
                   Password=account.password, Subject=account.user, Trace=trace, **docs)
    finally:
        if account.user and not account.cleanup().get('account_deleted'):
            raise RuntimeError('ordinary account cleanup failed')


def denial(profile, directory):
    return dict(URL=profile['identity_url'].rstrip('/'),
                OpenAPI=(Path(directory) / 'session.openapi.yaml').read_text(),
                Arazzo=(Path(directory) / 'session-denial.arazzo.yaml').read_text())

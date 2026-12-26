import subprocess
from unittest.mock import patch

import pytest

import identity_users_live_contract as live


@pytest.mark.parametrize('message', [
    'docker: toomanyrequests: Rate exceeded',
    'failed to fetch manifest: 429 Too Many Requests',
    'unexpected status code: 429',
])
def test_throttled_postgres_uses_same_locked_digest(message):
    image = live.upstream('library/postgres')
    failure = subprocess.CalledProcessError(125, 'docker', stderr=message)
    with patch.object(live, 'containers', []), patch.object(live, 'run', side_effect=[failure, None]) as run:
        live.docker('pg', image)
        first, retry = run.call_args_list
        assert first.args[:-1] == retry.args[:-1]
        assert first.args[-1] == image
        assert retry.args[-1] == 'mirror.gcr.io/library/postgres:' + image.split('postgres:', 1)[1]
        assert live.containers == [live.PREFIX + '-pg']


@pytest.mark.parametrize('repository,code,message', [
    ('library/postgres', 125, 'digest mismatch'),
    ('library/postgres', 125, 'unauthorized'),
    ('library/postgres', 125, 'port 429 is already allocated'),
    ('library/postgres', 125, 'manifest unknown'),
    ('library/postgres', 1, '429 Too Many Requests'),
    ('supabase/gotrue', 125, 'toomanyrequests'),
])
def test_other_failures_propagate(repository, code, message):
    failure = subprocess.CalledProcessError(code, 'docker', stderr=message)
    with patch.object(live, 'containers', []), patch.object(live, 'run', side_effect=failure) as run:
        with pytest.raises(subprocess.CalledProcessError):
            live.docker('test', live.upstream(repository))
        assert run.call_count == 1
        assert not live.containers


def test_mirror_failure_is_fatal():
    failure = subprocess.CalledProcessError(125, 'docker', stderr='toomanyrequests')
    with patch.object(live, 'containers', []), patch.object(live, 'run', side_effect=failure) as run:
        with pytest.raises(subprocess.CalledProcessError):
            live.docker('pg', live.upstream('library/postgres'))
        assert run.call_count == 2
        assert not live.containers

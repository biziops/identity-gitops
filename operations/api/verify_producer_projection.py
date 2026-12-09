"""Verify projections against the pinned, clean producer checkout, not a local lock alone."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[2]
FILES = frozenset(f'identity-{name}.yaml' for name in ('users', 'organization', 'privacy'))


def git(source, *args):
    return subprocess.check_output(['git', '-C', str(source), *args], text=True).strip()


def verify(source, root=ROOT):
    source = Path(source).resolve()
    projection = Path(root) / 'api/identity'
    lock = json.loads((projection / 'source-lock.json').read_text())
    if lock.get('repository') != 're8ch/cloud-functions' or lock.get('sourceDirectory') != 'openapi':
        raise ValueError('unexpected producer identity or source directory')
    revision = lock.get('sourceSHA', '')
    if not re.fullmatch('[0-9a-f]{40}', revision) or git(source, 'rev-parse', 'HEAD') != revision:
        raise ValueError('producer HEAD does not match source lock')
    if git(source, 'status', '--porcelain', '--untracked-files=all'):
        raise ValueError('producer checkout must be clean')
    if set(lock.get('files', {})) != FILES or {p.name for p in projection.glob('*.yaml')} != FILES:
        raise ValueError('projection file set must contain exactly the three reviewed contracts')
    for name in sorted(FILES):
        upstream_path = source / 'openapi' / name
        local_path = projection / name
        if upstream_path.is_symlink() or local_path.is_symlink():
            raise ValueError('contract files must not be symlinks')
        upstream = upstream_path.read_bytes()
        local = local_path.read_bytes()
        if local != upstream:
            raise ValueError(f'projection differs from pinned producer: {name}')
        if hashlib.sha256(upstream).hexdigest() != lock['files'][name]:
            raise ValueError(f'producer hash differs from lock: {name}')


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--source', required=True)
    verify(parser.parse_args().source)
    print('Verified three byte-exact Identity projections against clean pinned producer HEAD.')

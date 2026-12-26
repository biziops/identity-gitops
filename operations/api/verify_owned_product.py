"""Check public API projections against the supplier-owned implementation tree."""
from pathlib import Path
import hashlib
import json
ROOT = Path(__file__).resolve().parents[2]

def verify(root=ROOT):
    lock = json.loads((root / 'api/identity/source-lock.json').read_text())
    for name, expected in lock['files'].items():
        source = root / 'openapi' / name
        projection = root / 'api/identity' / name
        if source.is_symlink() or projection.is_symlink():
            raise ValueError('API source and projection must be regular files')
        if source.read_bytes() != projection.read_bytes():
            raise ValueError('supplier API projection differs: ' + name)
        if hashlib.sha256(source.read_bytes()).hexdigest() != expected:
            raise ValueError('supplier API digest differs: ' + name)
    manifest = json.loads((root / 'product/source-import.json').read_text())
    if manifest['repository'] != 'biziops/identity-gitops':
        raise ValueError('product source must be supplier-owned')
    for entry in manifest['files']:
        path = entry['path']
        if not (root / path).is_file():
            raise ValueError('missing supplier source: ' + path)

if __name__ == '__main__':
    verify()

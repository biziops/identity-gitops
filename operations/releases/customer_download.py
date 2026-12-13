"""Download fresh Linux/amd64 images, including all layers, before any apply."""
import concurrent.futures
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tarfile
import tempfile


def images(value):
    if isinstance(value, dict):
        for key, item in value.items():
            if key == 'image' and isinstance(item, str):
                yield item
            else:
                yield from images(item)
    elif isinstance(value, list):
        for item in value:
            yield from images(item)


def fetch(ref):
    if not re.fullmatch(r'[a-zA-Z0-9._:/-]+@sha256:[0-9a-f]{64}', ref):
        return False
    with tempfile.TemporaryDirectory() as root:
        env = dict(HOME=root, PATH=os.environ['PATH'], XDG_RUNTIME_DIR=root)
        # No daemon, stored credentials, registry mirrors or previously pulled layers.
        config = Path(root)/'registries.conf'
        config.write_text('short-name-mode="disabled"\n')
        env['CONTAINERS_REGISTRIES_CONF'] = str(config)
        # Kubernetes permits tag@digest. Transport clients require digest only.
        repo, digest = ref.split('@')
        repo = re.sub(r':[^/]+$', '', repo)
        name = (repo if '/' in repo else 'docker.io/library/'+repo)+'@'+digest
        try:
            result = subprocess.run(['skopeo','--override-os','linux','--override-arch','amd64',
                                     'copy','--retry-times','2','--src-no-creds','docker://'+name,
                                     'dir:'+root+'/image'], env=env, capture_output=True, timeout=300)
        except subprocess.TimeoutExpired:
            return False
        if result.returncode:
            err = result.stderr.lower()
            causes = (b'403', b'401', b'unauthorized', b'denied', b'manifest unknown',
                      b'no such host', b'timeout', b'certificate', b'too many requests')
            print(ref.split('@')[-1][:19], next((c.decode() for c in causes if c in err), 'transfer failed'))
        return result.returncode == 0


def check(refs, public=False):
    targets = sorted(set(refs))
    with concurrent.futures.ThreadPoolExecutor(3) as pool:
        results = list(pool.map(fetch,targets))
    for ref, ok in zip(targets,results):
        label = ref.split('@')[0] if public else ref.split('@')[-1][:19]
        print('OK' if ok else 'DOWNLOAD FAILED',label)
    if not all(results):
        raise SystemExit('Product maintainers must repair downloads before upgrade.')


if __name__ == '__main__':
    if sys.argv[1]=='inventory':
        import yaml
        refs = set()
        for path in Path('releases').rglob('*.yaml'):
            refs.update(images(list(yaml.safe_load_all(path.read_text()))))
        if not refs:
            raise SystemExit('Empty inventory')
        check(refs, public=True)
    elif sys.argv[1]=='bundle':
        with tarfile.open(sys.argv[2]) as bundle:
            check(images(json.load(bundle.extractfile('objects.json'))))
    else:
        check(sys.argv[1:], public=True)

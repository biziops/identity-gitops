"""Stage only reviewed static content; no runtime API generation."""
from pathlib import Path
import argparse
import shutil
import hashlib
import json
import sys
ROOT = Path(__file__).resolve().parents[2]

def build(output):
    output = Path(output)
    if output.exists():
        raise ValueError('output must be absent')
    shutil.copytree(ROOT / 'site', output)
    shutil.copytree(ROOT / 'api', output / 'api')
    sys.path.insert(0, str(ROOT / 'operations/customers'))
    from deployment_badges import render
    render(output / 'customer-status')
    inventory = json.loads((ROOT / 'api/contracts.json').read_text())
    for contract in inventory['contracts']:
        raw = (ROOT / contract['source']).read_bytes()
        if hashlib.sha256(raw).hexdigest() != contract['sha256']:
            raise ValueError('stale API source digest: ' + contract['id'])
        projection = ROOT / 'api/contracts' / (contract['id'] + '.json')
        if hashlib.sha256(projection.read_bytes()).hexdigest() != contract['projectionSha256']:
            raise ValueError('stale API projection: ' + contract['id'])

if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--output', required=True)
    build(parser.parse_args().output)

"""Generate reviewed deployment projections; never queries runtime or credentials."""
import hashlib
import json
from pathlib import Path
import yaml

ROOT = Path(__file__).resolve().parents[2]


def project():
    path = ROOT / 'api/contracts.json'
    inventory = json.loads(path.read_text())
    destination = ROOT / 'api/contracts'
    destination.mkdir(exist_ok=True)
    for contract in inventory['contracts']:
        raw = (ROOT / contract['source']).read_bytes()
        doc = yaml.safe_load(raw)
        contract['sha256'] = hashlib.sha256(raw).hexdigest()
        doc['servers'] = [{'url': contract['server']}]
        encoded = (json.dumps(doc, indent=2) + '\n').encode()
        (destination / (contract['id'] + '.json')).write_bytes(encoded)
        contract['projectionSha256'] = hashlib.sha256(encoded).hexdigest()
    path.write_text(json.dumps(inventory, indent=2) + '\n')


if __name__ == '__main__':
    project()

"""Strict OpenAPI format validation, separate from runtime acceptance."""
import json
from pathlib import Path
from openapi_spec_validator import validate_spec

ROOT = Path(__file__).resolve().parents[2]

if __name__ == '__main__':
    paths = sorted((ROOT / 'api/contracts').glob('*.json'))
    if not paths:
        raise ValueError('missing OpenAPI projections')
    for path in paths:
        validate_spec(json.loads(path.read_text()))
    print(f'validated {len(paths)} OpenAPI documents')

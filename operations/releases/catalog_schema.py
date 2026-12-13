"""Extract only the reviewed, already-public Catalog table definitions from Git."""
import hashlib
from pathlib import Path
import sys

SOURCE = Path(__file__).resolve().parents[2]/'sql/055_billing_marketplace_omni_ledger.sql'
APPROVED = '88e07943dd384e7cbd7975c657fe4c1221cc19793e5d86adce127c1c5eaffe91'


def schema():
    text = SOURCE.read_bytes()
    start = text.index(b'create table billing.services (')
    end = text.index(b'create or replace function billing.reject_pricing_mutation()', start)
    definitions = text[start:end]
    if hashlib.sha256(definitions).hexdigest() != APPROVED:
        raise ValueError('Review the schema-only export before changing the digest')
    return b'create schema billing;\n\n'+definitions


if __name__ == '__main__':
    sys.stdout.buffer.write(schema())

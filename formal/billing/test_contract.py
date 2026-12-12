"""Unverified model extensions must not pass the structural contract gate."""
import hashlib
import importlib.util
import json
from pathlib import Path
import shutil
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location('billing_model_check', Path(__file__).with_name('check.py'))
CHECK = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(CHECK)


class BillingModelContractTest(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.manifest = json.loads((ROOT / 'contracts/billing-model.json').read_text())
        for relative in set(self.manifest['modelSources']) | set(self.manifest['structuralSources']) | set(self.manifest['sqlInventory']):
            destination = self.root / relative
            destination.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(ROOT / relative, destination)
        (self.root / 'contracts').mkdir()
        self.save()

    def save(self):
        (self.root / 'contracts/billing-model.json').write_text(json.dumps(self.manifest))

    def test_repository_inventory_and_mapping_are_current(self):
        CHECK.verify(ROOT)

    def test_current_model_mapping_is_not_an_implementation_certificate(self):
        result = CHECK.verify(self.root)
        self.assertTrue(all(row['implementationStatus'] == 'refinement-required' for row in result['invariants']))

    def test_new_migration_with_neutral_filename_requires_classification(self):
        (self.root / 'sql/999_new_accounts.sql').write_text('alter table billing.accounts add column unsafe_credit bigint;')
        with self.assertRaisesRegex(ValueError, 'SQL migration inventory changed'):
            CHECK.verify(self.root)

    def test_identity_migration_cannot_hide_new_billing_structure(self):
        relative = next(path for path, record in self.manifest['sqlInventory'].items() if record['scope'] == 'outside-billing')
        with (self.root / relative).open('a') as file:
            file.write('\nalter table billing.accounts add column changed bigint;\n')
        with self.assertRaisesRegex(ValueError, 'cannot bypass structural mapping'):
            CHECK.verify(self.root)

    def test_changed_billing_sql_invalidates_refinement_mapping(self):
        path = self.root / 'sql/055_billing_marketplace_omni_ledger.sql'
        path.write_text(path.read_text() + '\nalter table billing.omni_transfer_refs add column extension text;\n')
        with self.assertRaisesRegex(ValueError, 'mapping is stale'):
            CHECK.verify(self.root)

    def test_refreshing_digest_does_not_allow_new_axioms(self):
        relative = 'formal/billing/Structure.lean'
        path = self.root / relative
        path.write_text(path.read_text() + '\naxiom arbitraryLedgerBalance : False\n')
        self.manifest['modelSources'][relative] = hashlib.sha256(path.read_bytes()).hexdigest()
        self.save()
        with self.assertRaisesRegex(ValueError, 'proof escape or trust declaration'):
            CHECK.verify(self.root)

    def test_unverified_implementation_status_is_mandatory(self):
        self.manifest['invariants'][0]['implementationStatus'] = 'proved'
        self.save()
        with self.assertRaisesRegex(ValueError, 'cannot attest implementation refinement'):
            CHECK.verify(self.root)

    def test_removing_model_and_obligations_cannot_pass(self):
        self.manifest['modelSources'] = {}
        self.manifest['invariants'] = []
        self.save()
        with self.assertRaisesRegex(ValueError, 'must be nonempty'):
            CHECK.verify(self.root)

    def test_comment_and_string_mentions_are_not_proof_escapes(self):
        source = '/- outer /- axiom -/ sorry -/\n-- admit\ndef label := "unsafe"\n'
        self.assertNotIn('axiom', CHECK.lean_code(source))
        self.assertNotIn('sorry', CHECK.lean_code(source))
        self.assertIn('def label', CHECK.lean_code(source))


if __name__ == '__main__':
    unittest.main()

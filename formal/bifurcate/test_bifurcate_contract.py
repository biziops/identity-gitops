"""The model gate must reject stale or falsely attested source without Lean."""
from pathlib import Path
import hashlib
import importlib.util
import json
import shutil
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location('bifurcate_contract', Path(__file__).with_name('check.py'))
CHECK = importlib.util.module_from_spec(spec)
spec.loader.exec_module(CHECK)


class BifurcateModelContractTest(unittest.TestCase):
    def test_current_model_is_locked_without_claiming_runtime_proof(self):
        self.assertEqual(CHECK.verify()['implementationRefinement'], 'required-separately')

    def fixture(self, root):
        for relative in ['contracts/bifurcate-model.json', 'formal/bifurcate/Measurements.lean',
                         'formal/billing/check.py']:
            target = root / relative
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(ROOT / relative, target)

    def test_stale_model_digest_is_rejected(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            self.fixture(root)
            with (root / 'formal/bifurcate/Measurements.lean').open('a') as file:
                file.write('\n')
            with self.assertRaisesRegex(ValueError, 'stale'):
                CHECK.verify(root)

    def test_new_proof_assumption_is_rejected_even_with_updated_digest(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            self.fixture(root)
            source = root / 'formal/bifurcate/Measurements.lean'
            source.write_text(source.read_text() + '\naxiom fabricated : False\n')
            path = root / 'contracts/bifurcate-model.json'
            doc = json.loads(path.read_text())
            doc['modelSources']['formal/bifurcate/Measurements.lean'] = hashlib.sha256(source.read_bytes()).hexdigest()
            path.write_text(json.dumps(doc))
            with self.assertRaisesRegex(ValueError, 'proof escape'):
                CHECK.verify(root)

    def test_model_cannot_self_attest_implementation(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            self.fixture(root)
            path = root / 'contracts/bifurcate-model.json'
            doc = json.loads(path.read_text())
            doc['implementationRefinement'] = 'proved'
            path.write_text(json.dumps(doc))
            with self.assertRaisesRegex(ValueError, 'cannot certify'):
                CHECK.verify(root)


if __name__ == '__main__':
    unittest.main()

"""Offline validator tests, never receipts for a rollout."""
import copy
import hashlib
import sys
import time
import unittest
from unittest.mock import patch
# The standalone migration and subscription pilot both ship a local release.py.
with patch.dict(sys.modules):
    sys.modules.pop("release", None)
    import ready


def fixture():
    data = dict(observed=int(time.time()), cluster='re8ch', results={})
    for name, (_, _, _, image, _) in ready.PINS.items():
        fields = [image, '/readyz', 'http', 'local-test']
        for kind, row in {
            'deployment': ['d', '', '4', '4'] + ['1'] * 5 + fields,
            'rs': ['r', '', 'd', '1', '1'],
            'pods': ['p', '', 'r', 'Running', 'True', 'true', image] + fields,
        }.items():
            data['results'][name + '/' + kind] = dict(
                stdout='\t'.join([ready.NS, name] + row), audit='local-test-' + name + '-' + kind)
    return data


class Evidence(unittest.TestCase):
    def test_fields(self):
        with self.assertRaises(ValueError):
            ready.validate(fixture())
        pins = {n: (*p[:-1], hashlib.sha256(b'local-test').hexdigest()) for n, p in ready.PINS.items()}
        with patch.dict(ready.PINS, pins):
            valid = fixture()
            ready.validate(valid)
            for kind, field, invalid in [
                ('deployment', 4, '5'), ('deployment', 9, '0'), ('deployment', 11, 'other'),
                ('rs', 4, 'other'), ('pods', 4, 'other'), ('pods', 7, 'false'),
                ('pods', 12, 'other'), ('pods', 10, '/livez'), ('pods', 3, 'deleting')]:
                evidence = copy.deepcopy(valid)
                row = evidence['results']['eighti-runtime/' + kind]
                cols = row['stdout'].split('\t')
                cols[field] = invalid
                row['stdout'] = '\t'.join(cols)
                with self.assertRaises(ValueError):
                    ready.validate(evidence)
            with self.assertRaises(ValueError):
                ready.validate(dict(valid, observed=valid['observed']-310))
            with self.assertRaises(ValueError):
                ready.validate(dict(valid, cluster='other'))


if __name__ == '__main__':
    unittest.main()

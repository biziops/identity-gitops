import unittest
from unittest.mock import patch
import journal as j


class JournalTest(unittest.TestCase):
    def test_snapshot(self):
        commits, releases = j.records(False)
        self.assertEqual(len(commits), len(j.data['commits']))
        self.assertEqual(len(releases), len(j.data['releases']))
        self.assertEqual(len(j.languages), 27)
        for sha in j.data['highlights']:
            self.assertIn(sha, commits)
            for row in j.languages.values():
                self.assertTrue(row[4][sha])

    def test_failure_preserves_snapshot(self):
        with patch.object(j, 'fetch', side_effect=OSError()):
            self.assertEqual(j.records(True), j.records(False))

    def test_refresh(self):
        commits, _ = j.records(False)
        new = 'f' * 40
        def fake(kind):
            if kind == 'commits':
                return [{'sha': new, 'commit': {'committer': {'date': '2026-01-02'}}},
                        {'sha': next(iter(commits))}]
            return [dict(tag_name=tag, published_at='2026-01-02', draft=draft, prerelease=preview)
                    for tag, draft, preview in [('test', False, False), ('draft', True, False),
                                                ('preview', False, True)]]
        with patch.object(j, 'fetch', fake):
            changed, releases = j.records(True)
        self.assertEqual(changed, {**commits, new: '2026-01-02'})
        self.assertEqual(releases, {'test': '2026-01-02'})


if __name__ == '__main__':
    unittest.main()

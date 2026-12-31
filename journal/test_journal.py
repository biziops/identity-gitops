import re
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


    def test_navigation_uses_journal_urls(self):
        sample = """<re8ch-navigator product="cluster" language-options='[{"value":"en","label":"English","href":"/"}]'>"""
        nav, footer = j.components(sample, 'en', '/')
        for element in (nav, footer):
            for code in j.languages:
                self.assertIn(f'/updates/{code}/', element)
        self.assertIn('home-href="/"', nav)
        self.assertIn('re8ch-navigator.js', j.CHROME)
        self.assertIn('re8ch-footer.js', j.CHROME)


    def test_home_footer_preserves_home_language_paths(self):
        sample = """<head></head><body><re8ch-navigator product="8iops" language-options='[{"value":"en","label":"English","href":"/"}]'></re8ch-navigator></body>"""
        _, footer = j.components(sample, 'ja', '/ja/')
        rendered = j.with_footer(sample, 'ja', footer)
        self.assertIn('locale="ja"', rendered)
        self.assertNotIn('/updates/', rendered)
        self.assertEqual(rendered, j.with_footer(rendered, 'ja', footer))


    def test_inquiry_never_replaces_the_page_tagline(self):
        for page in (j.source.parent / 'site').glob('**/index.html'):
            html = page.read_text()
            if 'exhibit/stage.js' not in html:
                continue
            first = lambda text: re.search(r'<p\b[^>]*>(.*?)</p>', text[text.index('</h1>'):], re.S)[1]
            rendered = j.with_inquiry(html, '<a href="https://re8ch.com/inquire?">Contact sales</a>')
            self.assertEqual(first(rendered), first(html), page)
            self.assertIn('Contact sales</a></p></main>', rendered)


if __name__ == '__main__':
    unittest.main()

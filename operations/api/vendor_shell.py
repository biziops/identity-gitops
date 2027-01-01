"""Copy the published header, footer and the pictures they show into site/shell.

    python3 operations/api/vendor_shell.py ../brand-assets 20270101-969d06f

bzops.net serves these files itself. They are byte for byte the published ones, so change them
in biziops/brand-assets and run this again. The folders keep their names, because both
components find their pictures relative to their own address.
"""
from pathlib import Path
import hashlib
import json
import re
import shutil
import subprocess
import sys

SHELL = Path(__file__).resolve().parents[2] / 'site/shell'


def vendor(source, release):
    source = Path(source)
    commit = subprocess.check_output(['git', '-C', source, 'rev-parse', 'HEAD'], text=True).strip()
    if subprocess.check_output(['git', '-C', source, 'status', '--porcelain'], text=True):
        raise ValueError('brand-assets has local changes')
    parts = [f'dist/{part}/{release}/re8ch-{part}.{kind}' for part in ('navigator', 'footer') for kind in ('css', 'js')]
    code = ''.join((source / part).read_text() for part in parts)
    files = {*parts, 'SVG/logo.svg'}
    for icon in re.findall(r'PRODUCTS/[\w./-]+\.(?:svg|png)', code):
        files.add(icon)
        # The components pick a form of the mark that shows on the current theme.
        for form in ('-dark', '-light', '-invert'):
            other = icon.replace('/icon.svg', f'/icon{form}.svg')
            if (source / other).exists():
                files.add(other)
    files.update(re.findall(r'company/documents/[\w.-]+', code))
    files.update(f'dist/trust-marks/{path.name}' for path in (source / 'dist/trust-marks').iterdir() if path.name in code)
    shutil.rmtree(SHELL, ignore_errors=True)
    for name in files:
        (SHELL / name).parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(source / name, SHELL / name)
    record = {'repository': 'biziops/brand-assets', 'commit': commit, 'release': release,
              'files': {name: hashlib.sha256((SHELL / name).read_bytes()).hexdigest() for name in sorted(files)}}
    (SHELL / 'source.json').write_text(json.dumps(record, indent=1) + '\n')


if __name__ == '__main__':
    vendor(*sys.argv[1:])

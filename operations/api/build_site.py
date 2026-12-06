"""Stage only reviewed static content; no runtime API generation."""
from pathlib import Path
import argparse
import shutil
ROOT = Path(__file__).resolve().parents[2]

def build(output):
    output = Path(output)
    if output.exists():
        raise ValueError('output must be absent')
    shutil.copytree(ROOT / 'site', output)
    shutil.copytree(ROOT / 'api', output / 'api')

if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--output', required=True)
    build(parser.parse_args().output)

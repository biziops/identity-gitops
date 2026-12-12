"""Check the Bifurcate model contract; main additionally requires Lean compilation."""
from pathlib import Path
import hashlib
import importlib.util
import json
import re
import subprocess

ROOT = Path(__file__).resolve().parents[2]


def verify(root=ROOT):
    manifest = json.loads((root / 'contracts/bifurcate-model.json').read_text())
    if manifest['version'] != 1 or manifest['compiler'] != 'leanprover/lean4:v4.19.0':
        raise ValueError('unreviewed Bifurcate model format/compiler')
    if manifest['implementationRefinement'] != 'required-separately':
        raise ValueError('model compilation cannot certify the implementation')
    spec = importlib.util.spec_from_file_location('billing_lean_contract', root / 'formal/billing/check.py')
    checker = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(checker)
    declarations = set()
    for relative, digest in manifest['modelSources'].items():
        path = checker.checked_path(root, relative)
        raw = path.read_bytes()
        if hashlib.sha256(raw).hexdigest() != digest:
            raise ValueError('stale Bifurcate model digest')
        code = checker.lean_code(raw.decode())
        if re.search(r'\b(?:sorry|admit|axiom|unsafe|native_decide|skipKernelTC)\b', code):
            raise ValueError('proof escape in Bifurcate model')
        declarations.update(re.findall(r'\b(?:theorem|def|structure|inductive)\s+([A-Za-z0-9_]+)', code))
    for invariant in manifest['invariants']:
        if not set(invariant['declarations']) <= declarations:
            raise ValueError('missing Bifurcate invariant declaration')
    return manifest


def main():
    manifest = verify()
    for relative in manifest['modelSources']:
        subprocess.run(['lean', '+' + manifest['compiler'], '-DwarningAsError=true', relative],
                       cwd=ROOT, check=True)
    print('Bifurcate model compiled; implementation/physical evidence refinement remains separate')


if __name__ == '__main__':
    main()

"""Check the normative Billing model and structural-source refinement boundary."""
from pathlib import Path
import hashlib
import json
import re
import subprocess

ROOT = Path(__file__).resolve().parents[2]
REQUIRED_INVARIANTS = {
    'ledger-and-account-shape', 'open-account-positive-posting', 'balanced-no-overdraft',
    'serial-execution', 'business-scoped-cross-owner-authority', 'immutable-idempotent-journal',
    'purchase-linked-bounded-refund', 'provider-platform-revenue-conservation',
}


def lean_code(source):
    """Remove strings and nested comments before checking forbidden constructs."""
    result, index, depth = [], 0, 0
    while index < len(source):
        if depth:
            if source.startswith('/-', index):
                depth += 1
                index += 2
            elif source.startswith('-/', index):
                depth -= 1
                index += 2
            else:
                index += 1
        elif source.startswith('/-', index):
            depth = 1
            index += 2
            result.append(' ')
        elif source.startswith('--', index):
            end = source.find('\n', index)
            index = len(source) if end < 0 else end
            result.append('\n')
        elif source[index] == '"':
            index += 1
            while index < len(source) and source[index] != '"':
                index += 2 if source[index] == '\\' else 1
            index += 1
            result.append(' ')
        else:
            result.append(source[index])
            index += 1
    if depth:
        raise ValueError('unterminated Lean block comment')
    return ''.join(result)


def checked_path(root, relative):
    path = root / relative
    if path.is_symlink() or root.resolve() not in path.resolve().parents or not path.is_file():
        raise ValueError('model source must be a repository-owned regular file: ' + relative)
    return path


def verify(root=ROOT):
    manifest = json.loads((root / 'contracts/billing-model.json').read_text())
    if manifest['version'] != 1 or manifest['compiler'] != 'leanprover/lean4:v4.19.0':
        raise ValueError('unreviewed model format or compiler')
    sql_names = {str(path.relative_to(root)) for path in (root / 'sql').glob('*.sql')}
    if sql_names != set(manifest['sqlInventory']):
        raise ValueError('SQL migration inventory changed; classify new migrations against Billing model')
    if not manifest['modelSources'] or any(not path.startswith('formal/billing/') or not path.endswith('.lean') for path in manifest['modelSources']):
        raise ValueError('Billing model sources must be nonempty checked Lean files')
    invariant_ids = [row['id'] for row in manifest['invariants']]
    if len(invariant_ids) != len(set(invariant_ids)) or set(invariant_ids) != REQUIRED_INVARIANTS:
        raise ValueError('missing or duplicate normative Billing invariant')
    source_names = {str(path.relative_to(root)) for pattern in manifest['structuralSourcePatterns']
                    for path in root.glob(pattern) if path.is_file()}
    for relative, classification in manifest['sqlInventory'].items():
        code = re.sub(r'--[^\n]*', '', checked_path(root, relative).read_text())
        mentions_billing = re.search(r'\b(?:billing|omni_ledger)\s*\.|\bschema\s+(?:if\s+not\s+exists\s+)?billing\b', code, re.I)
        if classification['scope'] == 'billing-structural':
            source_names.add(relative)
        elif (classification['scope'] != 'outside-billing' or not classification.get('reason')
              or mentions_billing):
            raise ValueError('Billing SQL cannot bypass structural mapping: ' + relative)
    if source_names != set(manifest['structuralSources']):
        raise ValueError('Billing structural source inventory changed; update model/refinement mapping')
    for relative, digest in {**manifest['structuralSources'], **manifest['modelSources']}.items():
        if hashlib.sha256(checked_path(root, relative).read_bytes()).hexdigest() != digest:
            raise ValueError('Billing model/refinement mapping is stale: ' + relative)
    declarations = set()
    for relative in manifest['modelSources']:
        code = lean_code(checked_path(root, relative).read_text())
        if re.search(r'\b(?:sorry|admit|axiom|unsafe|native_decide)\b', code):
            raise ValueError('new proof escape or trust declaration in Billing model')
        if re.search(r'\b(?:skipKernelTC|debug\.skipKernelTC)\b', code):
            raise ValueError('Billing model must be kernel checked')
        declarations.update(re.findall(r'\b(?:theorem|def|structure|inductive)\s+([A-Za-z0-9_]+)', code))
    for invariant in manifest['invariants']:
        if not set(invariant['modelDeclarations']) <= declarations:
            raise ValueError('model declaration missing for invariant: ' + invariant['id'])
        if invariant['implementationStatus'] != 'refinement-required':
            raise ValueError('model compilation cannot attest implementation refinement')
        if not set(invariant['implementationSources']) <= source_names:
            raise ValueError('unlocked implementation source in invariant mapping')
    return manifest


def main():
    manifest = verify()
    for relative in manifest['modelSources']:
        subprocess.run(['lean', '+' + manifest['compiler'], '-DwarningAsError=true', relative],
                       cwd=ROOT, check=True)
    print('Billing model compiled; structural-source mapping current; implementation refinement not asserted')


if __name__ == '__main__':
    main()

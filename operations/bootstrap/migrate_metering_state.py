"""One-time opaque outbox transfer to retained storage; never update accepted-state.

The bootstrap freezes the old producer only during its file-consistent snapshot,
keeps an encrypted recovery copy, imports into a new claim, then switches that
producer to the reviewed persistent-volume binding. The cloud writer reconciles
and accepts the reviewed release afterwards.
"""
import base64
import io
import json
from pathlib import Path
import subprocess
import sys
import tarfile

NS = 'observability-ai'
CLAIM = 'biziops-metering-state-v1'
HELPER = 'biziops-metering-state-import-v1'


def command(argv, *, data=None, timeout=120):
    return subprocess.check_output(['sudo', '-n', 'kubectl', *argv], input=data, timeout=timeout)


def object_read(kind, name):
    raw = command(['get', kind, name, '-n', NS, '--ignore-not-found', '-o', 'json'])
    return json.loads(raw) if raw.strip() else None


def migrate(items, recipient, backup_path):
    allowed = {('PersistentVolumeClaim', CLAIM), ('Job', HELPER),
               ('ConfigMap', 'birfucate-metering'), ('Deployment', 'birfucate-metering')}
    if {(d['kind'], d['metadata']['name']) for d in items} != allowed or any(d['metadata'].get('namespace') != NS for d in items):
        raise ValueError('bootstrap differs from the exact reviewed metering installation')
    old = object_read('deployment', 'birfucate-metering')
    if any(v.get('persistentVolumeClaim', {}).get('claimName') == CLAIM for v in old['spec']['template']['spec']['volumes']):
        print('Producer already uses the retained claim; no data copied or overwritten')
        return
    backup = Path(backup_path)
    if backup.exists():
        raise ValueError('recovery copy already exists; do not overwrite a prior migration')
    initial = [d for d in items if d['kind'] in {'PersistentVolumeClaim', 'Job'}]
    command(['apply', '--server-side', '--field-manager=biziops-state-bootstrap', '-f', '-'],
            data=json.dumps({'apiVersion':'v1','kind':'List','items':initial}).encode())
    command(['wait', '--for=condition=Ready', 'pod', '-l', 'job-name='+HELPER, '-n', NS, '--timeout=90s'])
    pods = json.loads(command(['get','pods','-n',NS,'-o','json']))['items']
    source = [p['metadata']['name'] for p in pods if not p['metadata'].get('deletionTimestamp')
              and any(c['name']=='collector' for c in p['spec']['containers'])]
    if len(source) != 1:
        raise ValueError('one existing producer is required for opaque state transfer')
    source = source[0]
    target = next(p['metadata']['name'] for p in pods if p['metadata'].get('labels',{}).get('job-name') == HELPER)
    def execute(pod, container, code, data=None):
        args=['exec','-n',NS,pod,'-c',container]
        if data is not None:args.append('-i')
        return command(args+['--','python3','-c',code], data=data, timeout=45)
    stopped = False
    try:
        execute(source,'collector','import os,signal; assert open("/proc/1/comm").read().strip().startswith("python"); os.kill(1,signal.SIGSTOP)')
        stopped = True
        archive = execute(source,'collector',
            'import io,tarfile,pathlib,sys; b=io.BytesIO(); t=tarfile.open(fileobj=b,mode="w"); '
            '[(t.add(str(p),arcname=p.name)) for p in [pathlib.Path("/var/lib/birfucate/outbox.db"),pathlib.Path("/var/lib/birfucate/outbox.db-wal")] if p.exists()]; '
            't.close(); sys.stdout.buffer.write(b.getvalue())')
        if not archive:
            raise ValueError('producer state snapshot is empty')
        encrypted = subprocess.check_output(['sops','--encrypt','--age',recipient,'--input-type','json',
            '--output-type','json','/dev/stdin'],input=json.dumps({'outboxArchive':base64.b64encode(archive).decode()}).encode())
        backup.parent.mkdir(mode=0o700,parents=True,exist_ok=True)
        with backup.open('xb') as stream:
            backup.chmod(0o600);stream.write(encrypted)
        result = execute(target,'import',
            'import io,tarfile,pathlib,sys,sqlite3; root=pathlib.Path("/state"); '
            'assert not (root/"outbox.db").exists(), "target already has data"; '
            't=tarfile.open(fileobj=io.BytesIO(sys.stdin.buffer.read()),mode="r:"); '
            'assert all(m.name in {"outbox.db","outbox.db-wal"} and m.isfile() for m in t.getmembers()); '
            't.extractall(root,filter="data"); '
            '[(p.chmod(0o600)) for p in root.glob("outbox.db*")]; '
            'db=sqlite3.connect(root/"outbox.db"); assert db.execute("PRAGMA quick_check").fetchone()[0]=="ok"; '
            'print("state-import-verified")', archive)
        if result.strip() != b'state-import-verified':
            raise ValueError('state import did not verify')
        # Only the reviewed configuration and volume binding change here.
        cm = next(d for d in items if d['kind']=='ConfigMap')
        command(['apply','--server-side','--force-conflicts','--field-manager=biziops-state-bootstrap','-f','-'],data=json.dumps(cm).encode())
        live=object_read('deployment','birfucate-metering')
        desired=next(d for d in items if d['kind']=='Deployment')
        patch=[{'op':'test','path':'/metadata/uid','value':live['metadata']['uid']},
               {'op':'test','path':'/metadata/resourceVersion','value':live['metadata']['resourceVersion']},
               {'op':'replace','path':'/spec/template','value':desired['spec']['template']}]
        command(['patch','deployment','birfucate-metering','-n',NS,'--type=json','-p',json.dumps(patch)])
        stopped=False
        command(['delete','job',HELPER,'-n',NS,'--wait=false'])
        print('Outbox imported and verified; encrypted recovery copy retained; persistent binding switched')
    finally:
        if stopped:
            try:execute(source,'collector','import os,signal; os.kill(1,signal.SIGCONT)')
            except subprocess.CalledProcessError:pass


if __name__ == '__main__':
    migrate(json.loads(sys.argv[1]),sys.argv[2],sys.argv[3])

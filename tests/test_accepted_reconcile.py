import json
from pathlib import Path
from types import SimpleNamespace
import pytest
import yaml
from test_ssa_release_executor import prepare, executor, NOW, canonical, digest, compile_bundle, rendered
from profile import replay_matrix, replay_provenance, REPOSITORY, WORKFLOW, ENVIRONMENT, AUDIENCE, SIGNER, REPLAY_AUDIENCE

ROOT=Path(__file__).resolve().parents[1]

@pytest.mark.parametrize('build_repository', ['re8ch/identity-gitops', REPOSITORY])
@pytest.mark.parametrize('fault',[None,'missing','unhealthy','blocked','digest','reference','inventory','force','rollback','actual-audience'])
def test_replay_requires_exact_healthy_acceptance(tmp_path,monkeypatch,fault,build_repository):
    c,op,bundle=prepare(tmp_path,sequence=2)
    c['spec']['authorityDomain']='identity-access'
    signer=f'https://github.com/{build_repository}/{WORKFLOW}@refs/heads/main'
    c['spec']['provenance'].update(repository=build_repository,workflow=WORKFLOW,environment=ENVIRONMENT,audience=AUDIENCE,signer=signer)
    archive,manifest=compile_bundle(c,rendered());bundle.write_bytes(archive)
    op['contractDigest']=digest(canonical(c))
    op['bundle'].update(reference=f'oci://ghcr.io/{build_repository.split("/")[0]}/identity-gitops-release/demo',digest=digest(archive),payloadDigest=digest(archive),signer=signer)
    op['github'].update(replay_provenance(c))
    op['previousApprovedDigest']=digest(archive)
    state=dict(releaseId='demo',sequence=1,healthyDigest=digest(archive),appliedDigest=digest(archive),payloadDigest=digest(archive),bundleReference=op['bundle']['reference'],inventoryDigest=op['inventoryDigest'])
    if fault=='missing':state=None;op['sequence']=1
    elif fault=='unhealthy':state['healthyDigest']='sha256:'+'0'*64
    elif fault=='blocked':state['blocked']=True
    elif fault=='digest':op['bundle']['digest']='sha256:'+'0'*64
    elif fault=='reference':op['bundle']['reference']='oci://registry.example/attacker'
    elif fault=='inventory':state['inventoryDigest']='sha256:'+'0'*64
    elif fault=='force':op['forceConflictObjects']=['apps/Deployment/demo/demo']
    elif fault=='rollback':op['action']='rollback'
    elif fault=='actual-audience':monkeypatch.setenv('EXECUTOR_AUDIENCE',AUDIENCE)
    store=SimpleNamespace(result=lambda _:None,state=lambda:state)
    if fault:
        with pytest.raises((executor.Rejected,ValueError)):executor.Executor(now=lambda:NOW).validate(c,op,bundle,store)
    else:assert executor.Executor(now=lambda:NOW).validate(c,op,bundle,store)[0]['releaseId']=='demo'

def test_matrix_and_workflow_have_no_publishing_inputs(monkeypatch):
    monkeypatch.chdir(ROOT)
    matrix=replay_matrix()
    assert {item["release-id"] for item in matrix} == {
        "identity-access-domain-observability-ai",
        "identity-access-domain-auth", "identity-access-domain-supabase-identity",
        "identity-access-domain-supabase-billing", "identity-access-domain-payments",
    }
    assert all(p['audience']==REPLAY_AUDIENCE for p in matrix)
    text=(ROOT/'.github/workflows/identity-access-reconcile.yml').read_text()
    workflow=yaml.safe_load(text)
    triggers=workflow.get('on',workflow.get(True))
    assert set(triggers['workflow_dispatch']['inputs']) == {'delivery_id', 'release_id'}
    assert set(triggers)=={'workflow_dispatch'}
    assert triggers['workflow_dispatch']['inputs']['release_id']['required'] is True
    assert '--replay-only' in text and 'accepted-bundle' in text
    publisher=yaml.safe_load((ROOT/'.github/workflows/static-release.yml').read_text())
    assert publisher['concurrency']['group']=='identity-access-static-release-${{ inputs.contract }}'
    assert publisher['jobs']['execute']['concurrency']=={'group':'identity-access-runtime-write-${{ needs.validate.outputs.release-id }}','queue':'max','cancel-in-progress':False}
    assert workflow['jobs']['reconcile']['concurrency']=={'group':'identity-access-runtime-write-${{ matrix.release-id }}','queue':'max','cancel-in-progress':False}
    assert 'packages: write' not in text
    assert 'flux push' not in text and 'cosign sign' not in text and 'compile_' not in text


def test_accepted_replay_never_recreates_missing_resources(tmp_path):
    from test_ssa_release_executor import Runner
    c, initial, bundle = prepare(tmp_path)
    state_dir = tmp_path / 'state'
    executor.Executor(runner=Runner(), now=lambda: NOW).reconcile(c, initial, bundle, state_dir, False)
    c['spec']['authorityDomain'] = 'identity-access'
    c['spec']['provenance'].update(repository=REPOSITORY, workflow=WORKFLOW, environment=ENVIRONMENT, audience=AUDIENCE, signer=SIGNER)
    archive, _ = compile_bundle(c, rendered())
    bundle.write_bytes(archive)
    op = dict(initial, operationId='00000000-0000-4000-8000-000000000002', sequence=2,
              contractDigest=digest(canonical(c)), github={**initial['github'], **replay_provenance(c)},
              bundle={**initial['bundle'], 'reference':'oci://ghcr.io/biziops/identity-gitops-release/demo',
                      'digest':digest(archive), 'payloadDigest':digest(archive), 'signer':SIGNER},
              previousApprovedDigest=digest(archive))
    store = executor.Store(state_dir, 'demo')
    state = store.state()
    state.update(appliedDigest=digest(archive), acceptedDigest=digest(archive), healthyDigest=digest(archive),
                 payloadDigest=digest(archive), bundleReference=op['bundle']['reference'])
    store.accept(state)
    from test_existing_objects import ExistingRunner
    runner = ExistingRunner('missing')
    with pytest.raises(executor.Rejected):
        executor.Executor(runner=runner, now=lambda: NOW).reconcile(c, op, bundle, state_dir, False)
    assert not any(argv[:2] == ['kubectl','apply'] for argv, _ in runner.calls)

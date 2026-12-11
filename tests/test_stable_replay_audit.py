import copy
import pytest
from test_ssa_release_executor import executor
from select_accepted_releases import bounded_matrix


def test_attempt_identity_does_not_change_or_claim_resource_metadata():
    objects = [{'apiVersion':'v1','kind':'ConfigMap','metadata':{'name':'synthetic',
                'annotations':{'delivery.re8ch.com/operation-id':'historical', 'unrelated':'preserved'}}}]
    original = copy.deepcopy(objects)
    first = executor.Executor.with_audit(objects, {'releaseId':'synthetic', 'operationId':'first'})
    second = executor.Executor.with_audit(objects, {'releaseId':'synthetic', 'operationId':'second'})
    assert first == second and objects == original
    annotations = first[0]['metadata']['annotations']
    assert annotations == {'delivery.re8ch.com/release-id':'synthetic', 'unrelated':'preserved'}


def test_scope_uses_only_the_reviewed_matrix():
    matrix = [{'release-id':'synthetic-a','contract':'contracts/a.yaml'},
              {'release-id':'synthetic-b','contract':'contracts/b.yaml'}]
    with pytest.raises(ValueError): bounded_matrix(matrix, '')
    assert bounded_matrix(matrix, 'synthetic-b') == [matrix[1]]
    with pytest.raises(ValueError): bounded_matrix(matrix, '../../unreviewed')

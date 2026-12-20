"""Build a one-shot input to signed delivery. Private records stay outside Git."""
from pathlib import Path
import json

from eighti_receipt import authorize, check_window, snapshot

NAME = 'eighti-receipts-v1'


def render():
    # Re-read live eligibility before packaging. The separately staged file must
    # match both signed digests again at runtime, before opening the token.
    check_window()
    authorize(snapshot())
    return signed_template()


def signed_template():
    """A locked workload still requires the audited, expiring private projection."""
    script = Path(__file__).with_name('eighti_receipt.py').read_text()
    approved = {
        '8iops/agent-runtime.v1': 'fe23441731f13e1b9b19a7e356d53f9186c30f08de9a031cae8038748716984f',
        '8iops/tool-catalog.v1': '7e8a0ece0c561f9cf9ea65cd56838b990525f087bd2b848121c5c389bd8f5ec0',
    }
    script = script.replace('APPROVED = {}', 'APPROVED = ' + repr(approved))
    script = script.replace('EXPIRES = 0', "EXPIRES = int(Path('/run/approval/expires').read_text())")
    container = {
        'name': 'deliver',
        'image': 'python:3.13-alpine@sha256:540c7d91f98ff6880174c40e99067bf5941eb54d818a7a5e094d188b196a934d',
        'command': ['python3', '-I', '-B', '-c', script],
        'securityContext': {'allowPrivilegeEscalation': False, 'readOnlyRootFilesystem': True,
                            'capabilities': {'drop': ['ALL']}},
        'resources': {'requests': {'cpu': '10m', 'memory': '32Mi'},
                      'limits': {'cpu': '100m', 'memory': '64Mi'}},
        'volumeMounts': [{'name': x, 'mountPath': '/run/' + x, 'readOnly': True}
                         for x in ('identity', 'approval')],
    }
    pod = {
        'serviceAccountName': 'birfucate-metering', 'automountServiceAccountToken': False,
        'restartPolicy': 'Never', 'enableServiceLinks': False,
        'securityContext': {'runAsNonRoot': True, 'runAsUser': 65532, 'runAsGroup': 65532,
                            'fsGroup': 65532, 'seccompProfile': {'type': 'RuntimeDefault'}},
        'containers': [container],
        'volumes': [
            {'name': 'identity', 'projected': {'sources': [{'serviceAccountToken': {
                'path': 'token', 'audience': 're8ch-usage', 'expirationSeconds': 600}}]}},
            {'name': 'approval', 'secret': {'secretName': NAME, 'items': [
                {'key': 'receipts.json', 'path': 'receipts.json'}, {'key': 'expires', 'path': 'expires'}]}},
        ],
    }
    return {'apiVersion': 'batch/v1', 'kind': 'Job',
            'metadata': {'name': NAME, 'namespace': 'observability-ai'},
            'spec': {'backoffLimit': 0, 'activeDeadlineSeconds': 90, 'template': {'spec': pod}}}


if __name__ == '__main__':
    print(json.dumps(render(), sort_keys=True))

"""Keep generated unknown query parameters on the wire.

requests drops [] / {} / None query values. That can turn a negative generated
request into a valid one while Schemathesis 4.29 retains negative metadata.
Serialize unknown values so the API actually receives and rejects those keys.
No cases or checks are filtered, and declared query values are untouched.
"""
import json
import schemathesis


@schemathesis.hook
def before_call(ctx, case, kwargs):
    if case.operation.path != '/v2/users' or case.method != 'GET' or not case.query:
        return
    for name, value in list(case.query.items()):
        if name not in {'page', 'perPage'} and not isinstance(value, str):
            case.query[name] = json.dumps(value, default=str)

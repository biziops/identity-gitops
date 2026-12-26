# Stage the Re8ch 8i installations

Use the existing audited supplier path under supabase_admin on the reviewed
paired identity and billing databases. This is specific to the two existing
Re8ch Credits contracts. Do not use a customer form or infer the caller from
membership. The customer organization and approval must first be verified in
the authenticated session. After returning to the management organization,
the broker supplies the same verified subject digest as the audience decision
in #690 using the psql variable `subject_sha256`. Never log the variable.

Run `python3 release.py projection` to render the one-time projection update.
It checks the source bodies from catalog-direct-v1, catalog-invocation-v1 and
eighti-read-v1. It grants only a narrow function to the Catalog owner. No
application receives billing table access. The Re8ch projection requires the
live issuer GET, approved audience, installed revision, ready binding, healthy
resolver, exact scope and an active unexpired subscription and entitlement.
The invocation resolver uses that same projection, including after revocation.

Run `python3 release.py pending` to render the separate staging transaction
and apply with psql -X -v ON_ERROR_STOP=1 through the approved broker. This
rechecks #689 and #690, creates two pending installations and two pending
bindings together, and refuses conflicts or replays. It never creates approvals,
calls tools, modifies subscriptions, records usage or marks anything ready.
Identity and Billing are separate databases. The actor check expires after
60 seconds and cannot provide a cross-database atomic snapshot.

Run `bash operations/migrations/eighti-re8ch-install-v1/test.sh` from the root
with PostgreSQL 17, PyYAML and Python 3 available. The script uses a private
socket-only PostgreSQL fixture. Its simulated ready states are test data only.

## Separate activation after rollout

The activation is for the reviewed runtime and controller in
8iops/agent-gitops#1539. It does not deploy them. From the trusted platform
session, run `python3 ready.py queries` to obtain the six argv arrays. Execute
each through the reviewed Re8ch platform_kubectl_exec on the self cluster.
Use only complete successful reads. Collect the first read's Unix time in
seconds, and feed the following shape to the renderer in memory.

```text
{"cluster":"re8ch","observed":<first read Unix seconds>,
 "results":{<each exact query key>:{"audit":<unique operationId>,"stdout":<raw TSV>}}}
```

The data must come directly from the authenticated broker. The renderer checks
the shape, production image and pin digests, deployment generations, ready
replicas, ReplicaSet ownership and running Pod readiness. It cannot verify the
origin of copied text. Do not accept a client-supplied evidence file. Keep
the six audit references with the receipt digest, without logging env values.

Pipe the evidence into `python3 ready.py rehearse`. Apply the resulting SQL
with the same audited supplier procedure as the pending stage. The rehearsal
always rolls back. For an approved activation, run `python3 ready.py apply`
with fresh evidence and the same subject verification. The transaction checks
the two exact pending installs, the original audiences and subscriptions, and
the current provider health. It requires both grants to be readable through
the live API, resolver and 8i projection before commit. Evidence expires after
five minutes. Recheck the deployment if the rollout changes or time expires.
No synthetic tool requests or billing events are needed or generated.

Run `bash operations/migrations/eighti-re8ch-install-v1/test-ready.sh` for the
isolated rollback, activation, stale evidence, replay and revocation checks.

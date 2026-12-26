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

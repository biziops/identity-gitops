# Customer delegation for Identity preferences

The customer installs the audited local interpreter once. It trusts an SSH
signing principal in a root-owned signers file, scoped to the namespace
biziops.identity.preferences.v1. A local grant pins issuer, scope, channel,
template SHA-256, feature allowlist, expiry and enabled flag. Delegate operations
are limited to this one typed RPC. Customers revoke future changes by disabling
the grant and can rotate signers independently. No subdelegation, cluster
credential, arbitrary migration or remote Python execution is granted.

The supplier signs product/preferences/stable.json with
`python3 operations/subscription/release.py SERIAL --signer PUBLIC_PATH [--locale]`.
Use a signing agent. Only monotonic signed releases on main are considered.
The customer pins the reviewed SQL compiler. New SQL templates require new
customer review. Changes unrelated to the signed payload do not trigger DDL.
The local operator observes public main with a separate unprivileged git user.
Releases expire after 30 days for new activation. An installed API keeps running.

Stage install.sh, bootstrap.sql, both units, subscription Python modules,
billing-acceptance/native_fixture.py, product/preferences/my_preferences.sql,
signers, installation.json and grant.json in a private customer directory.
Installation fields are database, rpc and profile (installed profile path).
Run install.sh with the private fixture profile path as its only argument on
the authorized host. Database bootstrap is one-time and requires an unused
schema and role. No Kubernetes objects are modified.

For an independent live check use the installed subscriber.py hot with the
same operator environment as the service. Both ordinary accounts are created
in the deployed IdP. Only account lifecycle uses the admin API. CRUD operates
through the public endpoint under caller tokens. Logout, refresh denial and
soft deletion are checked. Existing customer rows are never enumerated by
the operator. The private state file records active and rejected releases.
A pending activation is restored on restart. A failed check restores the
previous definition and rechecks it. No preference data is dropped on rollback.
An operator may put one candidate serial in the private reject-once file for
a controlled post-check rollback drill. The feed cannot request this.

## Hotcheck migration

Initialize the pinned engine with `git submodule update --init tools/hotcheck`,
then run `make -C tools/hotcheck linux`. Stage its hotcheck binary with
hotcheck/preferences.arazzo.yaml, api/preferences/openapi.yaml and
formal/assurance/Preferences.lean alongside the operator files. The Go binary
and workflow stay customer-pinned. The feed cannot replace any of them.
The local grant must explicitly allow theme.high-contrast before publishing
with --contrast. The previous catalog remains valid for rollback.

The operator opens two real accounts and reads capabilities live. It sends
only ordinary sessions to the executor over stdin. The executor compiles
the workflow against the installed OpenAPI document, runs required CRUD and
compensation, then waits for the operator to confirm logout, refresh denial
and account deletion. Only an accepted release gets the new receipt in its
atomic state. A failed release discards candidate evidence and a forced
baseline check issues fresh evidence for the restored release. The hot command
also forces a full run. Keep the automatically generated evidence.key private
in the customer state directory. Key loss invalidates earlier evidence.

Reuse is limited to 30 minutes and this particular catalog projection. Hash
the exact SQL definition except for the single recognized choices declaration.
Bind enabled keys globally and setting lists per key. The profile, grant,
local operator, model, policy snapshot, public endpoint, engine and contracts
are also inputs. The model covers key membership and list visibility. Any
future template that combines values across keys must invalidate the projection
and be reviewed before enabling reuse. The catalog preflight never uses a
cached result. Replay of an unchanged signed feed does not schedule a probe.

## Customer-local release checks

After initial acceptance, `subscriber.py status` reads the existing locked state
and current SQL fingerprint without migration or bootstrap. Historical records
without an acceptance timestamp report null. Keep this output on the host.

`subscriber.py hot --scope FILE` requires a private operator-provided JSON object
with domain `identity-access`, component `identity-preferences`, scenario
`identity.preferences`, receipt_id (sha256 digest), revision (accepted SQL
channel commit), environment and run (fresh canonical UUID). The caller must
independently verify that the current cluster receipt covers this SQL revision,
environment and endpoint. If no such linkage exists, withhold the scoped run.
A feed revision or a successful SQL check alone cannot prove SSA deployment.

On success stdout contains a JSON array of consumer and cleanup observations.
The forced two-account workflow checks persistence by RPC read-back. An independent
SQL count verifies absence before account retirement. The native receipt stays in
private PostgreSQL. Reject nonzero exits and incomplete output. Each retry needs
a fresh run ID. Existing scheduled checks do not enable this mode.

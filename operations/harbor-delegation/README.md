# Re8ch project membership

Catalog submits POST requests with the existing user session to
`/identity/rest/v1/rpc/harbor_membership`. The request is for the signed-in
subject, a Harbor username and the fixed Developer role on private project
`re8ch` (31). It cannot request administrator access or edit a role.
Active Re8ch owners and admins use their current live session to confirm their own
new or pending request. Other reviews still require the existing admin step-up. The inbox is durable. NOTIFY sends
only an empty wakeup after commit. No external email or chat is sent.

Approval expires after at most ten minutes. That deadline limits execution,
not the lifetime of an established native membership. The latter follows
Harbor project membership rules. A verified receipt records a point-in-time
readback, not an ongoing grant or a Docker push test.

## Activation boundary

This source change is not a production rollout. The Identity owner applies
the reviewed migration via the named delivery process. The approved provider
principal requires schema usage and execute on only
`core.harbor_dispatch(uuid,text,bigint)`, with no direct table grants.
Do not use a database owner, browser session or generic service role.
The migration grants no provider access by default.

Run dispatch.py under the existing trusted Strata operator process with
its installed harbor_access module, psycopg 3.2.4 or later, authenticated
operator client fixed to registry.re8ch.com, and a session-mode libpq
service named biziops_harbor_dispatch. Credentials remain at the operator.
Do not activate until the operator principal, verified issuer/subject
mapping, organization offboarding process and write authority for project
31 have been reviewed. The script never changes authentication settings,
rotates a secret, changes an existing role or removes a membership.

## Recovery

An interrupted claim is never queued for another POST. Inspect the request
and perform a read-only provider check using `dispatch.py --readback UUID`.
Only the verified subject, project, user and exact native role can complete
that receipt. If absent, keep the request unresolved for operator review.
Never reissue on timeout. Run `bash operations/harbor-delegation/check.sh`
in an isolated development environment with PostgreSQL tools on PATH.

Set RE8CH_HARBOR_BINDING_ID only from a provider-managed, approved binding
for this project and operation. The deployment must provide the reviewed
bifurcate_provider module (tested at biziops/bifurcate 3624489d7fbe1050611a01adb3e2f03b5754b0ab).
The executor checks native member creation permission before the claim,
then submits the exact authorized payload. Its environment is a trusted
boundary. Never allow a request to select a binding or operator origin.
Use check.sh --integration with pytest and psycopg to test the database,
scoped provider role, simulated native responses and caller receipt together.

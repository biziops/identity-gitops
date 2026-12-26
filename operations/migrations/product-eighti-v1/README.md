# 8i prepaid read metering

This directory stages the database integration for the agent directory and tool
catalog in [#565](https://github.com/biziops/identity-gitops/issues/565).
It has no automatic deployment step. It does not install customer bindings,
create subscriptions or open sales.

## Isolated regression

From the repository root, run the following as a non-root user with PostgreSQL
17 client and server binaries and Python 3 on PATH.

```sh
operations/migrations/product-eighti-v1/test.sh
```

The script starts a disposable PostgreSQL cluster with TCP disabled and a
private Unix socket. It ignores inherited connection targets, uses no customer
credentials and removes its data directory on exit. No existing database is
needed. The expected last line is `8i metering isolation and replay checks passed`.

The test uses the pinned 143 migration, the service and usage tables from 055
and the delegated read table from 007. The account, subscription, merchant,
operation and grant fixtures supply only the fields required by these tests.
The fixture grant function represents an installation authority returning a
customer binding. It does not prove that a live installation exposes that grant.

The harness first withdraws the ability to create a billing trigger and
checks rollback after the temporary permissions have been used. It then
installs successfully and runs the transaction-scoped assertions twice.
The assertions cover missing and ambiguous bindings, revision mismatches,
Credits conflicts, foreign receipts, balance exhaustion and duplicate usage.
The runtime role inserts usage before the operation completes. The deferred
trigger checks the final receipt at commit. The projection test includes
a timestamp rounded down before wallet enrollment.

## Installation boundary

The candidate SQL is a single transaction for the existing non-superuser
`supabase_admin` session on the writable `re8ch_billing` database. It checks
the recorded 143 digest and expects the eighti-read-v1 administration edge.
An installer with only `SET ROLE` from another session identity is rejected.
The installer needs the existing billing usage trigger, update and read
privileges, plus access to the approved grant function and subscription state.

During installation the existing owner creates a boolean receipt verifier.
Temporary schema, role and trigger execution permissions are removed before
commit. The installer does not acquire direct access to the operations table.
The runtime cannot manage sale approvals or debit balances directly.

The sale approval table starts empty. A separate review must pin a specific
tenant, service, binding and revision. A matching live grant must be unique.
Internal owner and admin bindings are excluded. An active or suspended Credits
subscription for the same service blocks the prepaid path. Existing Credits
customers should retain their current subscription. Before enabling sales,
verify customer-specific grant propagation, resolve any outstanding Credits
intents and prevent concurrent enrollment across both checkout paths.

Only completed GET operations with a matching organization, route, binding,
revision and successful response can consume prepaid calls. The later billing
projection must match the original debit and is marked settled to exclude it
from hourly Credits settlement. An unmatched prepaid projection fails closed
and requires reconciliation. A customer without a wallet retains the standard
Credits path.

The regression does not test a live customer installation, payment provider,
API or production outbox. Keep sales closed until the authority and runtime
have been verified together. Never run the fixture SQL on a shared database.

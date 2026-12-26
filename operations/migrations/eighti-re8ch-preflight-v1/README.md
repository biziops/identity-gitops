# Re8ch installation preflight for existing 8i subscriptions

The supplier check covers only the Re8ch organization's existing Agent Runtime
and Tool Catalog Credits subscriptions. It creates no subscription, approval,
installation, binding or payment. It never calls the same-organization
publication procedures to grant cross-organization access.

From a trusted supplier environment connected to the paired identity and billing
databases, run the following under the existing installer identity.

```sh
PGOPTIONS='-c default_transaction_read_only=on' psql -X -U supabase_admin -d re8ch_identity \
  -f operations/migrations/eighti-re8ch-preflight-v1/preflight.sql
```

The script only accepts a unique active Re8ch owner or admin as the candidate.
When multiple managers have selected Re8ch, the trusted caller can bind the
check to its authenticated subject using the psql variable `buyer_subject`.
Never obtain this value from a customer form. A successful check is a snapshot,
not permission to act as that user. Verify the authenticated caller and repeat
the checks in any future installation workflow before changing state.

Migration 112 binds the reservation and confirmation to one actor. Once
confirmed, subscriptions belong to the organization's Credits account. A new
manager can use an existing contract. The check verifies the subscription,
intent and live entitlement against the service and account.

The provider checks reconstruct the catalog-publication-v1 reference seal using
the original publisher and the pinned definitions. They compare the resolver,
service health, revision, audience, scopes and live OpenAPI operations. The
target requires an independently approved organization audience. A missing
approval, historical installation or duplicate active operation blocks a fresh
installation. A separate review is needed for reinstalls or withdrawn access.

The command prints per-service booleans without identifiers for individuals.
A nonzero exit blocks installation. The two database reads use independent
read-only transactions. No snapshot spans both databases.

## Local regression

Use PostgreSQL 17 binaries with pgcrypto, Python 3 and PyYAML. From the root,
run `bash operations/migrations/eighti-re8ch-preflight-v1/test.sh`. The script
reuses the private socket and supplier fixtures from eighti-health-v1. It
simulates cross-organization approval only inside that disposable cluster.
It exercises manager succession, revoked membership, account ownership,
subscription and entitlement conflicts, revision and binding failures, missing
audience approval and duplicate installation.

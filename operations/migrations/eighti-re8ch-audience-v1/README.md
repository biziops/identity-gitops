# Supplier audience approval for two existing Re8ch subscriptions

This one-time supplier decision covers only the published 8i Agent Runtime and
Tool Catalog revisions pinned in #689. It can add two organization audiences
for Re8ch in a single Billing transaction. It issues no purchase, invitation,
tool call, installation, credit transfer or role change.

## Authority

Verify the authenticated operator in the 8iops organization before returning
to the audited Admin broker. The supplier organization is fixed to 8iops.
The current broker context must be Admin. The authenticated caller must have
direct active owner or admin membership and management rights for Admin,
8iops and Re8ch, and own the matching active personal organization. The
applicant and approver are the same verified supplier manager, who must
also match the original publisher and provider audience approval.

The audited caller supplies the SHA-256 hex digest of the canonical user
subject UUID to psql as the variable `subject_sha256`. The digest selects
an identity. It cannot authenticate a caller or authorize an approval by
itself. Derive it only from a verified session and keep it out of public
logs. Do not infer an actor from a membership count or request a customer ID.

## Review and execution

Run `python3 render.py rehearse` from this directory to inspect the complete
SQL. The renderer checks the hash of the #689 preflight and reuses its
publication, binding and entitlement checks. The template alone is not an
executable migration. Use a dedicated psql process with `-X -v ON_ERROR_STOP=1`
and the existing supabase_admin installer identity on the paired databases.
Do not use a shared interactive session.

Identity is read in a read-only transaction. Billing must start its serializable
decision within 60 seconds of verification. There is no shared snapshot across
the two databases. The rehearsal follows the insertion and verification path
then rolls back. Check the transaction outcome independently. The printed
decision precedes the transaction end and is not a commit receipt.

Only after a separate operator review and backup, render `python3 render.py apply`.
The only difference is the final commit. Fresh approval requires both existing
contracts and no installation. While these conditions hold, replay accepts only
the identical active pair and preserves timestamps. Partial, changed, pending
or revoked records block the whole batch. Existing installations require
separate review. Reread both rows and compare all other installation and
billing state before proceeding with a separately authorized workflow.

## Isolated tests

Run `bash operations/migrations/eighti-re8ch-audience-v1/test.sh` from the
repository root using PostgreSQL 17 with pgcrypto, Python 3 and PyYAML.
The harness reuses #689's disposable paired databases. It verifies identity
and authority failures, revoked contracts, mismatched revisions, rollback
when a trigger suppresses one insert, exact replay, and revoked audience
protection. It checks that the other audience rows, subscriptions,
entitlements, bindings, installations and 8i operations remain unchanged.

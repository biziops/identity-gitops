# Independent 143 release

Only 143 is included. Keep checkout switches disabled. Ledger acquisition
stays disabled even with recent samples. The 8i readiness stub denies every
buyer until a separate reviewed installation supplies the tenant binding.
This release does not enable either provider, change login roles or grant
access to the eighti schema.

Run the renderer in this directory using Python 3.10 or later. Send each
rendered SQL file separately through the audited operator on the confirmed
re8ch_billing primary with psql -X -v ON_ERROR_STOP=1. The transaction selects
supabase_admin and checks the installed 141 and 142 source digests.

1. Render with `python3 release.py preflight` and run the read-only checks.
2. Run `./backup.sh NEW_PRIVATE_DIRECTORY` with an authorized backup identity
   on the primary. Keep the full archive on protected storage. Reading the
   archive and checking its hash does not verify restoration. Rehearse restores
   in isolation with the matching extensions, role inventory and trigger
   handling from the billing backup runbook.
3. Render with `python3 release.py rehearse`. The DDL, trigger checks and
   revision insert run in one transaction ending with ROLLBACK. From a new
   connection confirm that the previous revision state is unchanged.
4. For the approved deployment only, render with `python3 release.py apply`.
   This commits the same transaction. Replaying the same digest verifies
   the existing installation. A different recorded digest fails closed.
5. Render with `python3 release.py verify` and run in a separate session.
   Verify provider routing, API readiness, consumption and delivery independently.

For a failure before commit, roll back or disconnect. After commit, disable
checkout and retain existing paid orders, refunds and usage evidence. Repair
forward from reviewed revisions. Never replace a live billing database with
the pre-release dump over later transactions.

Run sql/tests/143_product_wallet.sql **only** on a disposable local PostgreSQL
database with 055 usage tables and RPC, 141 and 142, and both fixture merchants
configured. It temporarily replaces readiness checks inside a transaction that
rolls back. No fixture belongs in a production rehearsal.

# Production Hotcheck

The customer owns the approved runner, key and grant. This operator uses the
installed IdP and payment API. Only the operator sees provisioning credentials.
Ordinary short-lived identities perform all business requests. No production
row, credential, private receipt or exact execution timestamp belongs in Git.

| Profile | Always executed on promotion | Independently reusable |
| --- | --- | --- |
| identity | Password login, subject, refresh, subject, global logout and refresh rejection | Anonymous user denial |
| billing | Reserve, settlement, replay, refund controls, partial and final refunds, release and reconciliation | Anonymous wallet denial |
| bifurcate | Resource quota read, collector denial, precise metering, duplicate/conflict, over-capacity, settlement, refund, usage preservation and reconciliation | Anonymous quota denial |
| preferences | Capabilities and ordinary account lifecycle | Per-key CRUD and cross-subject isolation under the reviewed projection |

## Installation

Initialize tools/hotcheck, then run `make -C tools/hotcheck linux`. Run
`bash operations/live/stage.sh "$DEST"` with an empty private staging directory.
Verify the reviewed build and install its contents as root in /etc/biziops-live
(mode 0700, non-writable by other users). The existing Identity customer
installation supplies profile.json and a separate operator-owned live-grant.json
in /etc/biziops-preferences. Grant fields are enabled, expires (Unix seconds),
and services (an explicit list of permitted profile names). Use the existing
private 32-byte evidence.key under /var/lib/biziops-preferences. Keep the
customer lock and evidence key on the operator host. The preferences subscriber
also needs evidence.py next to subscriber.py. On first use it imports the prior
accepted state into PostgreSQL before archiving the legacy local snapshot.

Invoke the installed runner with the approved KUBECONFIG and
`python3 -EsB /etc/biziops-live/runner.py SERVICE --force` for an uncached run.
An operator can promote a new maximum native-chain duration with
`--limit-ms N`. Anonymous denials may be reused for at most 30 minutes under
the same profile and grant. Force verification after upstream policy changes.
The customer serializes both financial profiles on a shared book lock.
No periodic charge loop is installed.

## Accounting boundary

The first run creates a private custody schema in the installed Billing
database and a dedicated, inactive HOTCHECK commodity with no exchange or
pool participation. The operator verifies the serializable GnuCash writer
and fresh ordinary subjects. Only assurance wallets receive issuance.
The live model uses distinct consumer and supplier principals. While active
the model can be read by ID, but requires the same disabled internal unit for
its quota. Closure makes the model inactive and private. Funding and retirement
are paired native journal entries. History is retained. Neither external cash
nor customer Credits are used. No synthetic data is sent as physical collector
telemetry.

Each interrupted cycle is recovered under the same lock. Verify closed quotas,
refunds, balanced accounts and valid transfers before admitting another run.
A compensated cycle is never accepted. Customer evidence is append-only by
operator convention in hotcheck.events in the component database. HMAC
protects the receipt, not all PostgreSQL metadata. Failed candidates do
not replace the previous policy. Restoration runs the previous policy with
reuse disabled. Failure of that check remains recovery_failed. This restores
the check policy and compensates business effects. It does not downgrade
Kubernetes workloads or erase financial history.

### Split database HOT CHECK

Run native_rpc.py from the staged operator with /etc/biziops-preferences/identity-rest.url pointing at
the trusted customer **write** PostgREST base ending in /rest/v1. This file must be root-owned and writable only by root.
The release operator runs this check for Billing and Bifurcate. This path verifies eleven personal RPCs,
including duplicate measurements, repeated settlement and refund, isolation,
and closed-book reconciliation. It requires both live grants. The accepted
native_rpc event is independent of the legacy payment receipts.

Apply 093 as the Billing owner after provisioning an isolated login named
biziops_ledger_writer. Give it no memberships. In Identity, create a separate
postgres_fdw server of that name targeting Billing over TLS with a private
mapping only for the API owner. Never grant clients server usage. Apply 094
in an administrative transaction with SET LOCAL ROLE to the API owner after
BEGIN. RESET ROLE transfers only session_actor to the GoTrue table owner.
All calls including reads require POST on the write endpoint. PostgreSQL
serializable transactions are required for GnuCash posting. Retry a conflict
with unchanged measurement and refund keys. No cross-database writes to
Identity business data occur in the same request.

Run treasury.py from the same private stage for native organization and pool
acceptance. The billing release operator requires the native_treasury result.
Only the new disposable user's personal organization owns the FX fixture.
The two permanently inactive internal units HC_FXA and HC_FXB are barred from
quotes with other units. The existing HOTCHECK pool prohibition remains intact.
The operator recovers interrupted test balances under the financial lock.
There is no cash conversion. Postings and reconciliation evidence remain in PG.

## Non-cash validation in the admin organization

Use the audited Billing operator session as re8ch_billing_owner in re8ch_billing.
No application role or public endpoint is granted. Use a fresh UUID for a new
authorized batch and retain it for retries. Run psql with -X, -v run_id=UUID
and -f operations/live/credit_probe.sql. The default pair commits a 10 CREDITS
adjustment and its reversal atomically. Both remain in the journal. No
payment, revenue or provider callback is created.

Only for a separately authorized spendable grant, pass -v action=grant.
This makes 10 real transferable Credits available to admin. Repeat the same
UUID with -v action=reverse to return the full amount from available funds.
If funds were spent or reserved, reconcile them before reversal. Do not issue
a replacement batch to fund a reversal. Replaying a reversed grant cannot
reopen it. Reconcile both source references under credit-validation:UUID:admin:
and verify both transfers with billing.gnc_transfer_valid.

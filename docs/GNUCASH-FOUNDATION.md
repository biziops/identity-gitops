# Native GnuCash Billing foundation

GnuCash's native book is the intended accounting foundation, not an export-only
facade over a permanent second ledger. This first executable milestone creates
and reopens a real SQL book through the official GnuCash engine. The existing
OmniLedger production writer has not been switched by this experiment.

## Run and browse the native book

Install GnuCash 5 with its official Python bindings and SQLite/PG libdbi backends.
Run the distribution Python (not an unrelated virtual environment):

```sh
python3 tools/gnucash/native_book.py --sqlite /private/path/demo.gnucash \
  --report /private/path/demo-report.json
```

Open the closed `.gnucash` database in GnuCash. For a standalone synthetic
preview generated from the native read-back, run:

```sh
python3 tools/gnucash/render_demo.py --report /private/path/demo-report.json \
  --output /private/path/demo.html
```

All accounts, transactions,
splits, Credit commodities and transaction notes are native engine objects;
no handwritten imitation of GnuCash SQL tables is used. A separate PostgreSQL
book can instead use `--postgres-uri postgres://user@host/biziops_gnucash_demo_NAME`.
For an existing empty local demo database, tag its database comment
`biziops-native-gnucash-demo` and use `--initialize-empty-local-postgres`. This
mode requires a fresh database created from `template0`, local peer authentication, the disposable database-name prefix,
the exact purpose tag and zero user relations before native initialization.
A populated or untagged database is refused; no generic force mode is exposed. Credentials belong in the platform's private binding, never in the URI or Git.
Both backends require separate native create/reopen acceptance.

The synthetic book demonstrates independent compute/GPU Credit units, explicit
quota reservation, charge, original-linked refund, customer-published service
income and an explicitly authorized estimated cost provision. It has no cash
movement. Openings are synthetic equity, not a way for public APIs to mint funds.
Provisioning is a demo accounting policy, not automatic recognition of estimates.
USD and internal Credit totals are not added together or converted implicitly.

## Bifurcate and cost standard

- Service owners publish immutable selling-price model revisions in a named
  internal Credit unit. A consumer authorizes a quota and Credit budget.
- Measurements retain quantity/unit, measurement period, producer, evidence,
  model revision and resulting transaction/refund IDs. GnuCash transaction notes
  demonstrate these links; production custody needs an indexed extension schema.
- Cost basis is a separate input. `billing-cost-policy.schema.json` defines
  customer device > device class > cluster defaults > fair-reference precedence,
  resolved separately for each resource. Regions, hardware classes, spot versus
  on-demand, currency, quantity unit, validity window and source revision matter.
- A customer-approved zero with `explicitFree` is valid. A placeholder zero is
  missing data. If an approved current fair reference is unavailable, report
  unavailable rather than silently inventing a free resource or market price.
- Fair references need published source, dated methodology, matching hardware,
  region and units, a reviewed effective period and expiration. OpenCost's
  shipped example defaults are not automatically today's fair market value.
- Prices and quantities are decimal strings; calculation uses exact rationals.
  Split an observation at price-version boundaries; preserve the unrounded
  result and explicit currency rounding policy. Estimates never authorize
  customer charges, overwrite selling prices or execute a cash exchange.
- The supplied policy is **synthetic and expired outside its fixture window**.
  It must not become a production price catalog. A maintained approved fair
  reference catalog and production API ingestion remain separate work.

## Customer OpenCost prerequisite

An installation must discover OpenCost plus its Prometheus-compatible data
source and prove an allocation request returns the expected schema/window.
If absent, the installer must declare a pinned customer-scoped OpenCost release
through the bounded GitOps writer, then perform that probe. A Pod or health
response alone does not satisfy the prerequisite. Do not install a duplicate
OpenCost or replace the customer's pricing configuration.

Customers own their device-cost configuration. biziops reads and analyzes those
parameters; missing portions resolve against its approved reference catalog.
Customer selling prices remain independent from these infrastructure costs.
An existing OpenCost endpoint check in the collector is not allocation ingestion:
parsing allocation quantities, provenance and customer identity isolation must
be implemented and accepted before live cost analysis is claimed. This milestone
provides the policy/resolver, offline allocation parser and native book; it does
not claim a continuously running ingestion or an automated installer.

## Production transition acceptance

The selected online writer is a Serializable PostgreSQL native-book adapter.
It writes GnuCash transactions/splits and existing Bifurcate quota/idempotency
state in one database transaction, under a single book advisory fence. The
GnuCash application engine does not execute each API request. A separate engine
writer with a second connection cannot share that existing SQL transaction;
introducing an eventual queue would change synchronous financial guarantees.
The native format is now intended as canonical storage, not a mirrored ledger.

The application engine independently opens consistent private snapshots and
checks every balance; desktop concurrent production writes are not admitted.
REST reads remain authorized domain RPCs over that canonical native storage.
Unpriced legacy Credit denominations retain their original quantities; the
synthetic USD prices in the specimen are never imported as real valuations.
Source transfer IDs survive in native slots and the immutable source index;
native internal GUID ordering is a storage concern, not a changed API ID.

A book is an accounting entity, not automatically each login. Customer wallet
permissions remain enforced by Identity/organization grants and bounded RPCs;
ordinary customers receive no raw shared-book database credentials. The current
supplier settlement book must not be shared as another customer's full book.

Before cutover, prove GnuCash save atomicity/crash recovery, idempotency after
restart, concurrent quota safety, native PG round trips, source-linked history,
reconciliation against balances, per-book authorization, immutable posted entries
and reversals, backup/restore and native desktop reports. Extend Lean constraints
and native API tests to the chosen writer. Reconcile opening balances and history;
then hand off the active writer and accepted-state together. GnuCash provides
accounting semantics and tooling, not automatic SaaS concurrency or API security.

References: [native Python bindings](https://code.gnucash.org/docs/STABLE/python_bindings_page.html),
[SQL structure](https://code.gnucash.org/wiki/SQL),
[OpenCost custom pricing](https://opencost.io/docs/configuration/on-prem/).

## Read an allocation window privately

`opencost_analysis.py` consumes a captured native allocation response, preserves
its digest and exact quantities, converts byte-hours to GiB-hours, and resolves
each node/resource against the cost policy. Parse upstream JSON decimals without
a floating-point round trip. Unknown nodes, missing/stale prices and windows
that cross a price-version boundary remain visibly unavailable. It does not
post to a production book or replace a customer price configuration.

```sh
python3 tools/gnucash/opencost_analysis.py --allocation /private/allocation.json \
  --policy /private/customer-cost-policy.json --region REGION \
  --output /private/cost-analysis.json
```

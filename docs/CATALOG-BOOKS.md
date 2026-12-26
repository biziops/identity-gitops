# Catalog financial read model

POST /identity/rest/v1/rpc/billing_wallets returns the book and its live membership context in one call. A local organization selection cannot grant access. Do not accept an actor or a tenant list in browser inputs. The GnuCash SQL book is the only journal authority. Retain both wallet and quota escrow splits for transfers between them. No FX conversion. Values in atoms are strings with a separate commodity scale.

The reporting codes follow [account-books/bifurcate-software 0.1.0](https://github.com/biziops/account-books/blob/41a1ffe5309befb611c29ef64b7fe7992329721c/books/bifurcate-software/book.json). Use usage income 4110 and contra-revenue 4910. Do not import demo balances or valuations. Fees net of fee refunds are separate. Net receipts equal gross settled allocations less refunds and retained fees. No cost allocation without service attribution. Public services include published catalog entries and independent active public app tariffs, grouped by organization and denomination. External users cannot see the organization's settlement figures.

Show up to 3,000 latest personal splits, plus total count, full balances and running balance computed before truncation. New snapshots replace previous ones. Never cache private data across sessions. Run sql/tests/088_catalog_books.sql to compare both accounts and check tenant boundaries.

POST my_journal with wallet_id, section and cursor_before. Start with start, then pass next for each page of 20. A missing next ends the register. An error must never masquerade as a complete journal.
The latest 31 non-overlapping cost windows feed the management view. Run
operations/occupancy/service_cost.py run(day,namespace,catalog_name,mapping,source)
with the private customer's namespaces, pods and bucket service references. Omit source
for a dry run. Preserve mapping and evidence digest privately. Each window begins at
local midnight. An abbreviated window cannot be appended to or overwritten by this importer.

5110/5120 consume hardware by CPU and working set against allocatable capacity.
5160 allocates contracted connectivity by pod eth0 transmit share including internal
traffic. Reclassify storage backend costs to 5130 by object pool bytes and requested
Ceph PVC capacity. Retain idle and unmapped costs in shared overhead.
CNY management margin uses opening purchase rates and settled postings. Missing prices
or pending events prevent a final result. Allocations never debit a wallet.
Balances cover organization Credit only. Cash flows require pool receipts.

For platform-bifurcate only, the R640 root-cost supplier job reimburses admin
from re8ch for attributed platform cost. This settles existing expense, without
adding it again to P&L. Use the opening CNY purchase rate and round cumulative
Credits once, less paid atoms. Exclude shared, Ledger and missing values.
The one-time bootstrap includes three pinned windows and a noncash grant.
Never schedule bootstrap. From 2026-12-26 Shanghai time, daily.py imports each
closed day and settles in one serializable transaction. Failed days retry at
the next run. No automatic funding. Check journalctl -t re8ch-root-cost for
failures. Disable the supplier cron to pause. Never delete posted receipts.

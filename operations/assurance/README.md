# Owner-operated assurance for Re8ch

Run from the repository root at verified main. GitHub PRs check change hygiene
with read-only permissions. Main selects suites by source impact. Unknown paths
and missing history expand to both services. Manual validate runs the full set.
Use the existing customer-authorized operator account and bounded OIDC workflow.
There is no persistent new cluster credential.

1. Edit the transition model, run `python3 formal/assurance/check.py --write`
   and review the trace delta alongside the proof. A hand-edited oracle fails CI.
2. Keep a private installation JSON outside Git with host (SSH alias), kubeconfig
   (remote path), profile (remote Identity fixture profile), assets (remote
   Billing fixture directory with profile.json, postgrest and billing-api),
   source_database (DDL only), postgrest_sha256 and billing_sha256 (approved test executable).
   The operator must trust the exact scripts on signed main before running as root.
3. Run one service at a time or independently in parallel. Use the previous
   reviewed revision for that service as BASE.
   `python3 operations/assurance/deliver.py identity reconcile --base "$BASE" --installation "$CONFIG"`
   or substitute billing. Reconcile reuses the accepted artifact. Use publish
   only for a reviewed changed flat bundle after product digest promotion.
   No automatic image substitution or SQL migration is performed.
4. Use hot instead of reconcile to repeat only model and native probes, even at
   the same revision. Private service.hot.json and service.accepted.json next to
   the installation file record the last successful checks separately. Check
   revision and run before relying on an earlier receipt. Failed probes exit
   nonzero without advancing the local receipt. These receipts supplement the
   existing SSA state, they do not automatically roll it back.

Identity uses a disposable ordinary user at the live IdP. Revocation checks
refresh denial, not immediate expiration of already signed access tokens.
Billing uses synthetic Credits with installed schema definitions in a new
temporary database and isolated HTTP processes. Compare the executable hash
to the approved fixture, not to a container digest. This does not certify
live posting, external settlement, or equivalence for every possible input.

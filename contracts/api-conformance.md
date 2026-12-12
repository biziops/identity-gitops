# Native API conformance v1

`api/contracts.json` is the finite HTTP contract inventory. Each entry binds a
producer file, SHA-256, deployment server and exact method/path/operationId set.
`operations/api/project_contracts.py` produces reviewed JSON documents for
`api/index.html`; `conformance.py` rejects missing operations, unresolved references,
changed source and stale projections. Producer projections under `api/identity`
remain separate from deployment routing. Product source remains supplier-owned;
the native tenant transport belongs to the customer integration.

The published request page is `/identity-gitops/api/` on biziops GitHub Pages.
It uses the existing locally vendored Scalar 1.87.0, with authentication
persistence and telemetry disabled. No hosted Scalar proxy receives credentials.
Tokens are supplied by the caller; never prefill privileged keys in a static site.
Browser execution additionally requires the exact API origin to pass CORS. A
visible request button alone is not execution evidence.

## Closure, completeness and derivation

Closure means that, for a named contract revision, every supported input has a
declared response or explicit error, permissions and state transition; each
reference and operation resolves within its locked authority. The inventory is
the declared boundary, not a claim that every route in every binary has already
been inventoried. Extensions must add operation obligations before acceptance.
MCP HTTP envelopes do not replace tool argument contracts: initialize, obtain the
authenticated `tools/list` inputSchema and active Catalog revision, validate the
arguments, and reject JSON-RPC errors and `result.isError` even on HTTP 200.
New Catalog tools must acquire their own obligations. Never infer arbitrary
Kubernetes object permission from the transport's open `arguments` object.

Completeness is assessed against that finite boundary, per service, implementation
revision, schema digest and environment. Every operation needs positive, negative,
schema and authorization evidence; mutations additionally need lifecycle evidence.
`contracts/api-capabilities.json` enumerates those obligations. Empty evidence is
unverified. A generated test pass, timeout, skipped test, declaration or sibling
service success cannot fill an obligation.

Derivation means starting with one authenticated identity and deriving allowed
operations from membership, explicit grants, resource ownership and observed
state. Each lifecycle must exercise create → read → update → functional consumer
→ revoke/delete → absence. Test wrong role, another organization, another
namespace, missing/revoked grants, stale state and reconnect. Revocation timing
must respect the documented authority projection bound and fail closed after
that bound. Fixtures and all temporary authorities must be cleaned up.

## Executable gates

1. Run `python operations/api/conformance.py` for source/inventory/reference
   closure and the existing `verify_owned_product.py` projection lock.
2. Validate every `api/contracts/*.json` with OpenAPI Spec Validator 0.7.2.
   Run `python -m pytest -q tests/test_api_conformance.py` for drift and evidence
   rejection tests. Existing Go gateway and disposable Identity integration jobs
   continue to run Schemathesis 4.29.1.
3. In a disposable service fixture, run Schemathesis examples, coverage, fuzzing
   and stateful phases, with explicit authenticated roles and bounded operation
   allowlists. OpenAPI links should connect real returned identifiers. Generated
   invalid data does not replace a successful CRUD sequence. Provider callbacks
   require signature verification fixtures, not fake bearer authentication.
4. Run the real native account lifecycle client in service-backend
   `operations/acceptance/`; ordinary business operations use that account's
   password-grant token, not the bootstrap administrator's token. Preserve raw
   journals privately; publish sanitized claims and immutable evidence references.
5. For a service acceptance gate, supply JSON execution receipts with `key`,
   `dimension`, `result`, `schemaSha256`, `implementationRevision`, `environment`
   and `evidenceRef` to `conformance.py --receipts FILE --service CONTRACT_ID`.
   A receipt is a claim from the execution authority, not a cryptographic proof;
   its referenced evidence and revision must be independently verified by release
   automation. Receipts from different services never satisfy each other.
6. Run `lean +leanprover/lean4:v4.19.0 formal/api/Accounting.lean`.
   The proof has no unfinished goals. It proves its integer posting model only;
   SQL transactions, API implementations and provider behavior require refinement
   tests and runtime evidence. Do not expose Lean as an unauthenticated runtime
   code evaluator or make a theorem prover a dependency of login.

## Accounting acceptance

OmniLedger is the sole balance authority. Retain its existing account/transfer
adapter and serializable transaction requirement; do not create a second balance
cache or import another application's database as a parallel ledger. Monetary
amounts use integer minor units with explicit currency/credit units. Different
currencies and provider compute contributions require an explicit, versioned
conversion/issuance policy; no implicit conversion or automatic real charging.

The mandatory matrix is enumerated in `accountingAdditionalObligations`:
balanced postings; nonnegative customer balances; exact integer units;
serializable transactions; identical replay returning the same posting;
conflicting replay and concurrent duplicates rejected without a second posting;
bounded cumulative partial refunds; compensating entries rather than journal
deletion; usage actor/service attribution; immutable effective price/rate snapshot;
settlement replay; verified provider signature; reconciliation differences;
and foreign wallet/organization denial.

Funding → available → reserved → settled → refunded/released are distinct states.
A failed consumer releases its reservation; successful settlement moves escrow to
the supplier once. Provider notifications may arrive twice or out of order, and
must not mint Credits twice. Reconciliation must compare external provider
references, internal orders, OmniLedger transfer references and usage settlement,
report differences, and leave original postings immutable. A refund preserves its
original purchase relationship and cumulative bound. A provider contribution credit
must identify the provider, accepted capacity/usage evidence, policy revision and
unique issuance reference, and must not be confused with collected customer cash.

The existing SQL integration assertions under `sql/tests/055_*`, `057_*`, `059_*`
and `064_*` cover parts of this boundary; they do not establish the entire matrix.
Actual charge/refund/settlement acceptance follows these contract gates in an
isolated fixture first, then the explicitly selected payment-provider environment.
Do not silently enable automatic production charging as a documentation change.

## Sources

- [Scalar HTML integration](https://github.com/scalar/scalar/blob/main/documentation/integrations/html-js.md)
- [Schemathesis stateful testing](https://github.com/schemathesis/schemathesis/blob/master/docs/guides/stateful-testing.md)
- [OmniLedger core](https://docs.omnigres.org/omni_ledger/ledger_core/)
- [Lean installation](https://lean-lang.org/install/manual/)

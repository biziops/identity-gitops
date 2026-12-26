# BiziOps and Atlantic account ownership

The primary mailbox is a partial function from (trusted issuer, BiziOps UID,
tenant, Stalwart instance) to (instance, native account ID). Both directions
must agree. The owner index is independent of tenant so two tenants cannot
claim the same account on a shared instance. Shared folders use separate ACLs.

The trusted session supplies issuer, subject and tenant. Resolve the instance
through the authorized Pillars endpoint and the customer's management binding.
Read the native account by ID and compare its primary address with the
administrator's assignment receipt. Use the canonical BiziOps UID as sub
only when the issuer contract guarantees that equality. Resolve pairwise
subjects through the IdP before enrollment.

The Lean model checks the five fields of bindManagedUserEmail, exclusive
assignment, replay, renames and revision-based revocation. It assumes
authenticated inputs, a trusted administrator decision and an atomic change
of both indexes. A live implementation needs uniqueness on both keys and
a transactional revision check. A provider timeout requires readback before
another write. Revoke advances the revision without deleting mail.

A management receipt proves no data access. At runtime, verify the OIDC
signature, issuer, audience and expiry, then compare the provider's JMAP
primary account with the assigned account. Check the current connection
revision and scope on each operation. An administrator-confirmed login email
alone cannot establish the OIDC verified contact or a recovery grant.
Check the actual claims and any relevant mailbox ACLs separately.

Run `python3 formal/assurance/check.py` to check the proofs and synthetic
receipt examples. Production identity, DNS, delivery and recovery are
outside this proof.

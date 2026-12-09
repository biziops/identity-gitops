# biziops supplier and customer-data boundary

[The supplier declaration](../contracts/supplier.json) records product ownership
and the existing customer profile references. It creates no installation, runtime
grant or health evidence. The customer relationship declaration is maintained in
[RE8CH's consumer registry](https://github.com/re8ch/service-backend/tree/main/contracts/supplier-consumers).

The supplier owns generic code, interfaces, package publication, installation
protocol and product tests. The customer owns its instance configuration, identity
mappings, business data, credential custody, installation authorization and real
consumer acceptance. Test data is synthetic. Credentials stay in approved secret
systems; public source contains only reviewed non-secret references.

Existing customer profiles are historical delivery inputs awaiting reviewed
extraction, not generic product defaults. Inventory each profile before moving
it, establish its customer-controlled private destination and preserve required
immutable artifact and signer provenance. Customer data leaving RE8CH does not
belong in public supplier source. No actual customer records, private mappings
or credentials are to be introduced here as migration fixtures.

The canonical source and execution repository is `biziops/identity-gitops`.
Historical `re8ch/identity-gitops` artifacts retain their original reference,
contract bytes and signer. The accepted-bundle selector permits that provenance
only through hash-committed legacy contracts and a separately committed successor
contract. Historical target identity stays exact; accepted state still binds the
original inventory and artifact digest. New publication uses the biziops namespace and
signer; replay execution uses the new repository identity in both cases.

Identity and accounting databases, schemas, records, PVCs and credential payloads
remain in customer custody. Their independent extraction is tracked separately
in [RE8CH #4545](https://github.com/re8ch/service-backend/issues/4545).

RE8CH is the declared customer. There is no Atlantic Identity subscription.
Current delivery uses the bounded SSA ReleaseContract interface; no independent
native installer is claimed. Product-owned User Hub and application auth-gateway
runtimes retain their own source authority and are not copied into this repository.

Before repository handoff, verify destination App/Environment/package access,
exact new execution identity and current consumer behavior. Preserve old signed
artifact provenance as history; changing the repository name is not permission
to rewrite it. Customer-profile extraction and repository transfer are separate
migration steps.

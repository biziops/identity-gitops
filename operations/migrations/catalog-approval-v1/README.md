# Organization owner review

Run after catalog-native-mcp-v1 and catalog-audience-v3. Only the supplier
migrator can configure review. Verify the authenticated subject has an active
owner or admin membership in the selected organization before calling
`bifurcate.configure_owner_review(tenant, manager)`. This records an organization
policy and gives the actor no additional permissions. Commerce continues to
validate manager membership on every action.

An exact sealed native stage or replay now approves its own audience for an
enabled tenant. For existing drafts the supplier can also call
`bifurcate.approve_own_audience(tenant, manager, publication)`. The protected
admin lane uses this same operation after its pending insert. Ordinary tenant
submissions cannot target admin. The original subject and timestamp remain
on replay. Installation readiness still requires provider verification.

Commerce checks the exact revision audience before permitting owner review.
Run the disposable catalog-public-v1 suite to verify default review, opt-in,
protected audiences, denial and replay.

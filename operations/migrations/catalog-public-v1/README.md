# Public tool registration

Apply only to the billing authority after audience v3. The ledger database is out of scope. Verify the migration role, existing audience view, transactional outbox, projection consumer and recovery point before running migration.sql through an approved billing delivery. Run test.sql only inside a disposable database. It verifies same-organization isolation, two-manager approval, activation, replay and withdrawal.

The platform binds an independently verified upstream and exact service reference to a single organization in mcp_public_bindings. Default deny. Never use a sample endpoint, caller-provided credential or a cross-organization audience. Revoking a binding alone does not withdraw an active revision. Withdraw it first, verify cached calls fail and then disable its binding.

The authenticated Commerce API serves POST /v1/catalog/tools and a stateless MCP adapter at POST /v1/catalog/mcp. Both accept only a bearer identity with an active owner or admin membership in the selected application organization. The public MCP name is bifurcate_catalog_action. Client-supplied subject and tenant overrides are refused. Adding this producer does not update a consuming plugin automatically.

For acceptance, bind two independent managers and an ordinary consumer. Submit a sealed revision, request registration, validate, reject self-approval, approve and publish as a different manager, then activate with the previous revision precondition. Check status, discovery and an actual invocation from a pre-existing consumer session. Withdraw with a reason and verify both listing removal and cached denial. Ensure another organization cannot see or operate the tool. An indeterminate mutation response requires readback before retry.

# Directory publication contract

This migration is for the Billing supplier after the native tool authority. It grants no application role access. Keep it offline until the supplier can verify current GoTrue subjects and manager roles in the same active organization, service ownership and resolver registration. The database cannot attest Identity membership. Never accept these arguments from HTTP clients or forward a browser session into Billing.

Use the existing Billing migration owner in a serializable transaction. Supply the verified organization and manager, resolved service and binding references and the immutable directory definition. Generate the definition with the 8iops/agent-gitops #1061 generator using the reviewed provider audience. The digest locks its PostgreSQL JSONB representation. Review a changed digest as a new migration.

1. Call bifurcate.directory_publication with action plan and no seal. Review the returned metadata and full definition.
2. Revalidate the original manager and apply the exact planSha256 with action apply. Persist the returned references. An exact replay reads the same draft. Conflicting or retired rows cannot be adopted.
3. Revalidate both managers before action approve with the independent manager and original seal. This only approves the same-organization audience. Cross-organization and administrative publication are excluded.

The installation and binding remain pending and the revision stays draft. Verify the actual installation, endpoint and delegated caller before a separate supplier decision on readiness and publication. Continue with catalog-provider-v1 and independent Commerce review only after verified readiness.

Run python3 operations/migrations/catalog-public-v1/verify_local.py against disposable PostgreSQL binaries. The runner applies this migration twice.

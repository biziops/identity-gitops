# 8i installation

The Billing owner projects the immutable, customer-reviewed
`billing-eighti-install-input-v1` ConfigMap via four required keys.
`organization`, `installation`, `accountUID` and `issuer` must match the live
identity gateway installation and the actual ServiceAccount UID. Replacing an
account requires a separately reviewed rebind. The subject is the SHA256
digest of the ordered compact JSON array of issuer, organization, installation
and account UID, prefixed by `svc:`. No account credential enters the Job.

`tools.json` projects the four locally implemented operations from
8iops/agent-gitops source df92bc122022565da574ce69b558ebb23b2575f9.
Resolve local argument schema references inline and restrict Define to
the implemented displayName field. Keep CatalogTool fields in Go declaration
order and schema maps in sorted order for the revision digest. The local
publication is restricted to the owning tenant. This migration grants no
agent or service mutation entitlements and cannot replace a revoked revision.

Run `python3 operations/migrations/eighti-install-v2/release.py`, then regenerate
the domain cohort. Check the workload's live authenticated self-description
separately after the exact runtime and gateway deployments.

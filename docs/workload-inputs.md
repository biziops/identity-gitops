# Workload input decisions

The trusted builder or executor uses a dedicated projected service account
token with the single audience `https://auth.re8ch.com/auth/v1/workload-input-decision`.
POST the exact JSON scope to that endpoint with Bearer authorization.
Never mount that token in customer code. A storage resolver must check the
same scope online with the original token. A decision is not a bearer grant.

Only platform administrators may manage the `auth/workload-input-grants`
ConfigMap. Its `grants.json` is a JSON array of records with an `identity`
(the existing workload binding fields Organization, Installation, Namespace,
Account, AccountUID and Issuer), `scope`, and UTC RFC3339 `expiresAt`. Only a
secret scope also has `secretName` and `secretKey`. Keep credentials out of the
grant and use immutable, version-specific Secrets local to the approved
workload namespace. Deliver the same reviewed policy to all gateway replicas.
Missing or ambiguous grants deny access. Removed grants stop new decisions
when each projected file updates. Check propagation before claiming revocation.
Existing mounts and completed reads require separate workload lifecycle action.

The scope contains tenant (the identity organization), workload, phase,
revision, resourceRef, version, operation (read), audience, kind, target
(relative path or secret ID) and templateSha256 (lowercase hex over the
consumer's canonical workload template including the complete input set).
The resource reference is `binding://<tenant>/provider/<32 lowercase hex>`.
For file and config inputs include lowercase hex sha256 and integer sizeBytes.
For secrets omit both. Each scope is an exact match.

* Build uses project/repository, phase build, a 40-character commit, HTTPS
  source, relative dockerfile and audience harbor-supply-chain-worker.
* Runtime uses namespace/name, phase runtime, a sha256-prefixed immutable
  image digest and audience workload-executor. Omit source and dockerfile.

A successful response contains allowed=true, bindingRef equal to resourceRef
and expiresAt bounded by 60 seconds, token expiry and grant expiry. A secret
decision also contains secretName and secretKey. Reject every other result.
Consumers must bind the returned reference to the same request and enforce
the local namespace, target, version, byte limit and digest before use.

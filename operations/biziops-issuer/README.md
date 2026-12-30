# BiziOps issuer deployment order

Keep this chart disabled until the upstream client and deployment inputs exist.
The RE8CH hosting environment is selected in broker/upstreams.json, not by
the two product sites. The only downstream issuer is https://bzops.net.

1. Build functions/site-sign-in/Dockerfile.issuer using functions/site-sign-in
   as context. Pin the reviewed digest. Provision a dedicated database and
   restricted DB role. Apply broker/store.sql as schema owner. For linked login,
   install postgres/global_identity.sql first in the same database, grant schema
   usage and execute on identity_registry.primary_subject to the issuer role.
   Configure the registry RPC to use that same database. Grant only required
   CRUD on oidc_objects. Protect database storage, backups and signing keys.
2. The default upstreamClientId is registered for https://bzops.net/auth/callback/re8ch
   on RE8CH (public PKCE). Override it for other hosting environments. Set
   AUTH_COOKIE_KEY and optionally
   AUTH_CLIENT_SECRETS in runtimeSecret. Use a distinct cookie key per host.
   Mount signing.json (private JWKS with kid) and cookies.json (an array of
   strong independent cookie keys) via signingSecret. Use the bzops.net TLS
   certificate and preserve the Host header. Keep identical keys across replicas.
3. Route only the issuer endpoints, including /.well-known/openid-configuration,
   /oauth/*, /interaction/*, /login/*, /identity/rpc/* and /auth/* to this service.
   Validate metadata, issuer, JWKS, both code flows, consent, storage access,
   denial and logout before changing product clients. The product callbacks are
   declared in functions/site-sign-in/broker/clients.json and issuer.mjs.
   The optional /login/auth.re8ch.com path accepts an authorization request.
   Only configured domains are eligible. Products never select an upstream.
4. Roll out Pillars first, then Strata together with its ledger adapter.
   A Firebase login cannot mint the legacy storage token. Deny those calls
   until an independent service authorization is available. Site logout clears
   the product session only. No cross-site logout is implied.
5. On failure restore the previous site worker and storage backend together.
   Do not turn off the issuer while clients still use it. Do not change unrelated
   Atlantic mail, admin OIDC, GitHub deployment credentials, or machine grants.

The local drill uses Chrome and a real PostgreSQL adapter. All hostnames
resolve to loopback in that browser. Upstream Auth and the ledger are fixtures.
Run npm ci inside functions/site-sign-in/broker. Set NODE_PATH to a directory
containing playwright-core, PILLARS_DIST and STRATA_DIST to the two site builds,
and GITOPS_ROOT to the parent of network-gitops-idp and storage-gitops-idp.
Run bash render-check.sh from the broker directory.

## RE8CH bindings

In re8ch-bzops wait for the bzops-issuer instance to report projectionReady.
The provider supplies the database owner URI at bzops-issuer-db / uri. Use
the reviewed installer to provide biziops-ghcr-pull in each workload namespace.
Verify package read access to the pinned digest before rollout. Configure
databaseCaConfigMap with ca.crt for private trust roots. Verify the DNS name
against the server certificate. Do not disable TLS verification.

For a fresh install render a separate migration release with a unique name.
Use the reviewed store.sql from the image source revision. Check the Job for
completion before starting any issuer replicas.

    helm template bzops-init-v1 operations/biziops-issuer --set migrate=true \
      --set-file schemaSql=functions/site-sign-in/broker/store.sql

The provider projection is the dedicated database owner. For the long-running
issuer provide bzops-issuer-runtime-db with a separate URI binding scoped to CRUD
on oidc_objects. Never put the migration URI in runtimeSecret. The migration
does not create Firebase links or change any upstream identity database.

The platform certificate release can render this chart separately with
requestCertificate=true in re8ch-bzops. It needs the DNS-01 issuer to be
authorized for bzops.net. Wait for the Certificate to be Ready and keep
requestCertificate=false on the workload release. The tenant workload API
does not accept Certificate objects.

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
4. Move one site first: Pillars, as described below. Strata follows later, together
   with its ledger adapter. A Firebase login cannot mint the legacy storage token.
   Deny those calls until an independent service authorization is available.
   Site logout clears the product session only. No cross-site logout is implied.
5. Do not turn off the issuer while a site still uses it. Do not change unrelated
   Atlantic mail, admin OIDC, GitHub deployment credentials, or machine grants.

## Moving Pillars, and going back

Merging this directory or the site registry moves nobody. In sites.json pilrs.org
lists biziops as a `closed` source, so every site still signs in with RE8CH, also
when someone deploys the shared Worker for another reason.

**What stays the same.** A person is keyed by source and subject. The issuer passes
on the RE8CH subject and names RE8CH in the `idp_iss` claim. The Worker refuses a
token without it and reports `user.key` as `{source: "re8ch", subject}` on both
paths. Consumers store `user.key`; `user.source` only says which way they came in.
Accounts, memberships and balances are not copied or changed.

**Before.** All of these on the real issuer, not the drill:

- discovery, JWKS and both replicas answer on https://bzops.net, and the public
  pages of that host still work (they are served by GitHub Pages today);
- the RE8CH client accepts https://bzops.net/auth/callback/re8ch;
- a test account gets the same subject through the issuer as directly from RE8CH;
- the database can be restored, and signing keys have an offline copy;
- the owner has been told the time of the switch and agreed.

**Switch.** In sites.json, for pilrs.org only, set `defaultSource` to `biziops` and
`closed` to `["re8ch"]`. Deploy the shared Worker with the same AUTH_COOKIE_KEY.

- People already signed in stay signed in until their 12-hour session ends, then
  sign in through the issuer. Nobody has to act.
- A sign-in that was under way at RE8CH still completes.
- Old links with `source=re8ch` go to the issuer.

Then sign in, reload and sign out on pilrs.org, compare `user.key` with the value
from before, and check that stsil.com and 8i.fyi are unchanged.

**Go back** if sign-in fails, a subject differs, or the issuer is unavailable.
Swap the two values again and deploy, or run `npx wrangler rollback`. New sign-ins
use RE8CH at once and sessions from either path stay valid, so nothing has to be
migrated back. If the issuer itself cannot be trusted, also remove the `biziops`
client: that ends every session it vouched for. Its database can be discarded; it
holds sign-in state only.

**After.** Keep `re8ch` as a closed source for at least 12 hours, and longer while
going back should remain possible. Move the next site only after a week without a
return to RE8CH.

The separate product image (Dockerfile.product) has its own cookies and knows only
BiziOps. It cannot keep existing sessions or go back this way, so do not use it for
this move.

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

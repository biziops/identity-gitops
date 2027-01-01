# Site sign-in

One Cloudflare Worker that signs people in on the product sites, each on its own
domain. It is a client of the identity sources, not an identity provider: it
issues no login tokens. The optional linking host records verified account pairs in a separate registry.

| Address on every site | Purpose |
| --- | --- |
| `GET /auth/start?source=re8ch&return_to=/path` | Starts signing in. Without `source`, the default of the site is filled in. |
| `GET /auth/callback/<source>` | Where the source sends people back. Register this exact address with it. |
| `GET /auth/session` | The sources of this site and who is signed in. |
| `POST /auth/logout` | Ends the session on this site. The session at the source stays. |

A person is identified by source and subject together, never by email address.
A session lasts 12 hours and is sealed in a cookie, so it cannot be ended for one
person; a new `AUTH_COOKIE_KEY` ends all sessions on all sites.

## Services behind a site

A site can list `forward` rules: `{"path": "/hive/", "to": "https://service.example", "source": "re8ch"}`.
Requests under that path go to the same path of the service. When a page of the
site asks and the person signed in with that source, the Worker adds their access
token. A caller that sends its own `Authorization` keeps it. The service then
decides, as it does for any other caller.

`"idTokens": ["google"]` in a rule names further sources whose ID token is passed on
instead of an access token. Use it for a service that checks issuer, audience and
signature itself and has nothing to ask at that source. It never gets a token that
opens something else. A source has one kind of token per site, so do not also make
it the `source` of another rule there. The session then ends with the ID token,
after one hour for Google.

For such a site the access token is kept too, sealed in a second cookie, so it
never reaches the page or another source's service. It is not renewed: when it
expires, `/auth/session` names nobody any more and the page starts signing in again. A service
that belongs to a customer should get its token from the browser directly, not here.

## Registry

[`sites.json`](sites.json) lists the `sources` (with their `owner` organization
and issuer) and the `sites` (with the client ID each source gave them, and the
default source). To add a site: register its callback address with the source, add
the site here and add its routes in [`wrangler.jsonc`](wrangler.jsonc). The issuer
must support OpenID Connect discovery and be reachable from the internet.

A source listed in a site's `closed` starts no new sign-in and is not offered, but
sessions that it vouched for stay valid. This is how a site changes source, and
changes back, without signing people out. A source with `keeps` passes on the
subjects of another source and must name it in the `idp_iss` claim. `user.key` in
`/auth/session` is that original source and subject: store this, not `user.source`.
See [moving Pillars](../../operations/biziops-issuer/README.md#moving-pillars-and-going-back).

Only RE8CH is an owner today. Before an outside owner is added, sessions must be
endable per person and the owner's claim to the organization must be checked.

## Settings and deployment

| Secret | Value |
| --- | --- |
| `AUTH_COOKIE_KEY` | 32 random bytes, base64url |
| `AUTH_CLIENT_SECRETS` | Optional: `{"<site>": {"<source>": "<secret>"}}`, for sources that issue client secrets |
| `AUTH_CLIENT_SECRET_<SITE>_<SOURCE>` | Optional: one such secret by itself, such as `AUTH_CLIENT_SECRET_STSIL_COM_GOOGLE`. It wins over the entry above, and setting it leaves the other secrets alone |

```sh
node --test functions/site-sign-in/*.test.mjs
cd functions/site-sign-in && npx wrangler deploy
```

Merging does not deploy. An error here affects every site, so check signing in and
out on one of them after each deployment, and roll back with `npx wrangler rollback`.

## Optional BiziOps global identity

One trusted linking host handles both sign-ins. On that host, visit
`/auth/link`, sign in with RE8CH and Supabase, review both issuer/subject
pairs and confirm within five minutes. This does not switch the current
site session. A subsequent `GET /auth/session` includes `user.globalId` for
either account (null before linking). An unavailable registry returns 503.
The browser response is for display. Services must verify their own caller
before resolving a subject. Never trust a global ID supplied by a browser.

1. In a single shared PostgreSQL database provision a dedicated NOLOGIN
   role `biziops_linker`. Apply [global_identity.sql](../../postgres/global_identity.sql)
   once as a schema owner, independently of the local Identity installations.
   Expose `identity_registry` to PostgREST, granting the authenticator
   membership in the linker role. Only the trusted Worker may assume that
   role. Its RPCs accept verified subjects and must never be granted to app users.
2. Enable the Supabase OAuth server with OIDC and a consent page. Register
   separate clients with exact callbacks `https://HOST/auth/callback/re8ch`
   and `https://HOST/auth/callback/supabase`. Add the verified Supabase
   discovery issuer as `sources.supabase` in sites.json and both client IDs
   to that host's clients. Add its /auth/* route in wrangler.jsonc.
   Keep confidential client secrets in AUTH_CLIENT_SECRETS.
3. Set LINK_HOST to the exact host, LINK_RPC_URL to the HTTPS PostgREST
   RPC base ending in /rpc and LINK_RPC_TOKEN to a secret JWT scoped to
   biziops_linker. Configure LINK_API_KEY if the gateway requires a
   publishable key. Rotate credentials before expiry. Do not use service_role.
4. Verify both sign-ins, cancellation, conflict and matching IDs in staging.
   Unset LINK_HOST to disable linking and lookup without deleting data.

An exact pair is idempotent. A conflicting pair cannot transfer ownership.
There is no automatic email matching, account merge, self-service unlink,
permission transfer or wallet migration. Preserve issuer identifiers across
deployments. Changing an issuer creates a different identity namespace.

For the isolated Chrome regression, install pg and playwright-core in a
temporary npm prefix, set NODE_PATH to its node_modules and run
`bash link.chrome.sh` with Chrome, OpenSSL, Node 24 and PostgreSQL on PATH.
The test uses two simulated OIDC issuers and a direct PostgreSQL adapter for
the PostgREST calls. No production secrets or accounts are required.

## Optional Firebase password fallback on the linking host

Add a firebase source with issuer https://securetoken.google.com/PROJECT_ID,
and clients.firebase equal to PROJECT_ID. Set FIREBASE_PROJECT_NUMBER and
FIREBASE_WEB_API_KEY from the same Firebase web app. Keep re8ch as the
default. Do not add Firebase as a forward source. Remove the Firebase client
before disabling LINK_HOST. Existing production sites have no Firebase client.

Use /auth/link while the primary works. Confirm the RE8CH subject and
Firebase UID. This can add a third issuer to an existing global identity.
The browser submits credentials to Firebase and posts only its ID token
and a state value to the same-origin callback. The Worker verifies the
signature and project, checks the live account, and resolves the linked ID.
Its Firebase session expires by token expiry. It confers no primary API token.
Unverified addresses do not establish a link or appear as verified email.

For new default, auto or re8ch sign-ins, the Worker probes primary discovery.
Only transport failure or HTTP 5xx plus a responding Firebase project with
the expected number qualifies for automatic fallback. Discovery does not
test the upstream login UI or token endpoint. Denials and malformed discovery
stop login. The next healthy primary probe restores primary preference.
The explicit firebase path still requires a prior link. Binding always
starts at the primary. Registry downtime blocks resolution. No data replication
or session migration takes place.

Regenerate the decision table from formal/assurance with
`lean --run Provider.lean > ../../functions/site-sign-in/provider.gen.mjs`.
Run `python3 formal/assurance/check.py` from the repository root to check drift.

For a live drill set BIZIOPS_FIREBASE_DRILL=1 and FIREBASE_WEB_API_KEY
for the isolated biziops-identity-trial app only. Run the same Chrome script.
It creates and removes one synthetic Firebase user. Primary and Supabase
OIDC are local fixtures, and the registry uses a disposable local database.

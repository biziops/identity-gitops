# Site sign-in

One Cloudflare Worker that signs people in on the product sites, each on its own
domain. It is a client of the identity sources, not an identity provider: it
issues no tokens and keeps no user records.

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

Only RE8CH is an owner today. Before an outside owner is added, sessions must be
endable per person and the owner's claim to the organization must be checked.

## Settings and deployment

| Secret | Value |
| --- | --- |
| `AUTH_COOKIE_KEY` | 32 random bytes, base64url |
| `AUTH_CLIENT_SECRETS` | Optional: `{"<site>": {"<source>": "<secret>"}}`, for sources that issue client secrets |

```sh
node --test functions/site-sign-in/*.test.mjs
cd functions/site-sign-in && npx wrangler deploy
```

Merging does not deploy. An error here affects every site, so check signing in and
out on one of them after each deployment, and roll back with `npx wrangler rollback`.

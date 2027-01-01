# bzops.net pages

`page.html` is the only template, `locales/` has one text file per language, and
`python3 operations/api/build_site.py --output DIR` makes the pages.

## Who can sign in on a page

[`sign-in.json`](sign-in.json) lists the identity providers and says which ones each page accepts.

```json
{
 "providers": {
  "re8ch": { "name": "RE8CH", "logo": "SVG/logo.svg", "domain": "auth.re8ch.com" },
  "acme": { "name": "Acme", "issuer": "https://id.acme.example", "client": "bzops" }
 },
 "pages": {
  "default": { "federation": ["re8ch", "acme", "*"] },
  "usage": { "source": "re8ch" }
 }
}
```

- A provider with a `domain` is registered with the issuer https://bzops.net, which stands in front of it.
- A provider with an `issuer` is used by the browser directly. It has to follow the
  [open protocol](https://github.com/biziops/bifurcate/blob/main/docs/protocol/v0.md). `client` may be left
  out if it reads `https://bzops.net/client.json` or registers clients itself.
- `source` accepts one provider, `federation` several. `*` accepts any provider that the person types.
- The first provider of a page is the one that “Sign in” in the header opens.
- `manage` lists pages of the provider itself: `security`, `organizations`, `billing`. They are shown to the
  people it signed in. Without it, the `account_management_uri` of the provider's discovery document is used.
- Pages: `home`, `account`, `apps` and `usage`. A page without a rule of its own uses `default`.

An account is the pair of issuer and subject. Signing in with another provider is another account; nothing is
merged by email, and a provider's token goes to that provider only. These rules decide what the page offers.
They do not replace the checks of the services behind it.

## Header and footer

`../shell/` holds the published header, footer and pictures of biziops/brand-assets, unchanged. To update:

```sh
python3 operations/api/vendor_shell.py ../brand-assets RELEASE
```

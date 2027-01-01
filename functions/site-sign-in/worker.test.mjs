import { cutover } from './cutover.mjs';
import test from 'node:test';
import assert from 'node:assert/strict';
import registry from './sites.json' with { type: 'json' };
import { readFile } from 'node:fs/promises';
import { signIn, siteConfig } from './worker.mjs';

const issuer = 'https://idp.example/auth/v1';
const b64 = (value) => Buffer.from(typeof value === 'string' ? value : JSON.stringify(value)).toString('base64url');
const sites = {
  sources: { re8ch: { owner: 're8ch', issuer }, other: { owner: 'acme', issuer: 'https://other.example' } },
  sites: {
    'pilrs.org': { defaultSource: 're8ch', clients: { re8ch: 'pillars', other: 'x' } },
    'stsil.com': { defaultSource: 're8ch', clients: { re8ch: 'strata' } },
  },
};
const env = {
  AUTH_CLIENT_SECRETS: JSON.stringify({ 'pilrs.org': { re8ch: 's:cret', other: 'y' } }),
  AUTH_COOKIE_KEY: Buffer.alloc(32, 7).toString('base64url'),
};
const pair = await crypto.subtle.generateKey({ name: 'ECDSA', namedCurve: 'P-256' }, true, ['sign', 'verify']);
const jwk = { ...await crypto.subtle.exportKey('jwk', pair.publicKey), kid: 'k1' };

async function idToken(claims, header = {}) {
  const text = `${b64({ alg: 'ES256', kid: 'k1', ...header })}.${b64(claims)}`;
  return `${text}.${Buffer.from(await crypto.subtle.sign({ name: 'ECDSA', hash: 'SHA-256' }, pair.privateKey, Buffer.from(text))).toString('base64url')}`;
}

// An identity source that answers with the given claims, and records what it was sent.
function source(t, change = {}) {
  const seen = { discovery: 0 };
  t.mock.method(console, 'error', () => {});
  t.mock.method(globalThis, 'fetch', async (url, options) => {
    const address = url.url ?? String(url);
    if (address.endsWith('/.well-known/openid-configuration')) {
      return Response.json({ issuer: address.replace('/.well-known/openid-configuration', ''), authorization_endpoint: `${issuer}/oauth/authorize`, token_endpoint: `${issuer}/oauth/token`, jwks_uri: `${issuer}/jwks` });
    }
    if (address === `${issuer}/jwks`) return Response.json({ keys: [jwk] });
    if (address === `${issuer}/oauth/token`) {
      seen.token = { form: new URLSearchParams(options.body), authorization: options.headers.Authorization };
      const claims = { iss: issuer, aud: 'pillars', sub: 'u1', exp: Date.now() / 1000 + 300, nonce: seen.nonce, email: 'a@example.org', email_verified: true, name: 'Ann', ...change.claims };
      return Response.json({ access_token: change.access ?? 'TOKEN', expires_in: 3600, id_token: change.token ? await change.token(claims) : await idToken(claims) });
    }
    if (address.startsWith('https://api.example/')) {
      seen.service = url;
      return new Response('served', { status: 200, headers: { 'Set-Cookie': 'theirs=1', 'Cache-Control': 'public' } });
    }
    throw new Error(`unexpected request to ${address}`);
  });
  return seen;
}

const jar = (response) => response.headers.getSetCookie().filter((c) => !c.includes('Max-Age=0')).map((c) => c.split(';')[0]).join('; ');
const get = (path, cookie = '', options = {}) => signIn(options.sites ?? sites).fetch(new Request(`${options.site ?? 'https://pilrs.org'}${path}`, { headers: { Cookie: cookie, ...options.headers }, method: options.method, body: options.body }), options.env ?? env);

async function begin(seen, path = '/auth/start?source=re8ch&return_to=/en/account/') {
  const response = await get(path);
  const to = new URL(response.headers.get('Location'));
  seen.nonce = to.searchParams.get('nonce');
  return { response, to, state: to.searchParams.get('state'), cookie: jar(response) };
}

test('without a source the default one is named in the address', async (t) => {
  source(t);
  const response = await get('/auth/start?return_to=/en/account/');
  assert.equal(response.headers.get('Location'), 'https://pilrs.org/auth/start?source=re8ch&return_to=%2Fen%2Faccount%2F');
  assert.equal((await get('/auth/start?source=evil')).status, 400);
  assert.equal((await get('/auth/start?source=constructor')).status, 400);
});

test('a person signs in, is recognised and signs out', async (t) => {
  const seen = source(t);
  const { response, to, state, cookie } = await begin(seen);
  assert.equal(to.searchParams.get('redirect_uri'), 'https://pilrs.org/auth/callback/re8ch');
  assert.equal(to.searchParams.get('code_challenge_method'), 'S256');
  assert.match(response.headers.getSetCookie()[0], /^__Host-sign-in=.*; Path=\/; Secure; HttpOnly; SameSite=Lax/);
  const back = await get(`/auth/callback/re8ch?code=c1&state=${state}`, cookie);
  assert.equal(back.headers.get('Location'), 'https://pilrs.org/en/account/');
  assert.equal(seen.token.authorization, `Basic ${btoa('pillars:s%3Acret')}`);
  const digest = await crypto.subtle.digest('SHA-256', Buffer.from(seen.token.form.get('code_verifier')));
  assert.equal(Buffer.from(digest).toString('base64url'), to.searchParams.get('code_challenge'));
  assert.ok(!back.headers.getSetCookie().join().includes('TOKEN'));
  const session = jar(back);
  assert.deepEqual((await (await get('/auth/session', session)).json()).user, { source: 're8ch', subject: 'u1', key: { source: 're8ch', subject: 'u1' }, name: 'Ann', email: 'a@example.org' });
  const moved = { ...sites, sources: { ...sites.sources, re8ch: { owner: 're8ch', issuer: 'https://new.example' } } };
  assert.equal((await (await get('/auth/session', session, { sites: moved })).json()).user, null);
  assert.equal((await (await get('/auth/session', session, { site: 'https://stsil.com' })).json()).user, null);
  assert.equal((await get('/auth/logout', session, { method: 'POST', headers: { Origin: 'https://evil.example' } })).status, 403);
  assert.equal((await get('/auth/logout', session)).status, 405);
  const out = await get('/auth/logout', session, { method: 'POST', headers: { Origin: 'https://pilrs.org' } });
  assert.equal(out.status, 204);
  assert.match(out.headers.getSetCookie()[0], /^__Host-session=;.*Max-Age=0/);
});

test('a source without a client secret is a public client', async (t) => {
  const seen = source(t);
  const { state, cookie } = await begin(seen);
  const response = await get(`/auth/callback/re8ch?code=c&state=${state}`, cookie, { env: { ...env, AUTH_CLIENT_SECRETS: undefined } });
  assert.match(jar(response), /^__Host-session=/);
  assert.equal(seen.token.authorization, undefined);
  assert.equal(seen.token.form.get('client_id'), 'pillars');
  assert.ok(seen.token.form.get('code_verifier'));
});

test('answers that do not fit the sign-in are refused', async (t) => {
  const seen = source(t);
  const { state, cookie } = await begin(seen);
  const swapped = cookie.replace('__Host-sign-in', '__Host-session');
  for (const [path, jarred] of [
    [`/auth/callback/re8ch?code=c&state=wrong`, cookie], [`/auth/callback/re8ch?code=c&state=${state}`, ''],
    [`/auth/callback/other?code=c&state=${state}`, cookie], [`/auth/callback/re8ch?code=c&state=${state}&iss=https://other.example`, cookie],
    [`/auth/callback/re8ch?error=access_denied&state=${state}`, cookie], [`/auth/callback/re8ch?code=c&state=${state}`, `${cookie}; ${cookie}`],
  ]) {
    const response = await get(path, jarred);
    assert.match(response.headers.get('Location'), /\?login=failed$/, path);
    assert.equal(jar(response), '', path);
  }
  assert.equal(seen.token, undefined);
  assert.equal((await (await get('/auth/session', swapped)).json()).user, null);
});

test('ID tokens that are not for this sign-in are refused', async (t) => {
  const cases = {
    issuer: { claims: { iss: 'https://other.example' } }, audience: { claims: { aud: 'someone' } }, party: { claims: { aud: ['pillars', 'x'], azp: 'x' } },
    nonce: { claims: { nonce: 'old' } }, expired: { claims: { exp: 1 } }, 'no expiry': { claims: { exp: undefined } }, nobody: { claims: { sub: undefined } },
    unsigned: { token: async (claims) => `${b64({ alg: 'none' })}.${b64(claims)}.` },
    forged: { token: async (claims) => { const [h, , s] = (await idToken(claims)).split('.'); return `${h}.${b64({ ...claims, sub: 'admin' })}.${s}`; } },
    key: { token: (claims) => idToken(claims, { kid: 'k2' }) },
  };
  for (const [name, change] of Object.entries(cases)) await t.test(name, async (inner) => {
    const seen = source(inner, change);
    const { state, cookie } = await begin(seen);
    const response = await get(`/auth/callback/re8ch?code=c&state=${state}`, cookie);
    assert.equal(response.headers.get('Location'), 'https://pilrs.org/en/account/?login=failed');
    assert.equal(jar(response), '');
  });
});

test('an address the source does not vouch for is left out', async (t) => {
  const seen = source(t, { claims: { email_verified: false } });
  const { state, cookie } = await begin(seen);
  const session = jar(await get(`/auth/callback/re8ch?code=c&state=${state}`, cookie));
  assert.equal((await (await get('/auth/session', session)).json()).user.email, null);
});

test('people only return to pages of this site', async (t) => {
  for (const path of ['//evil.example', 'https://evil.example/', '/\\evil.example', '/auth/start']) {
    const seen = source(t);
    const { state, cookie } = await begin(seen, `/auth/start?source=re8ch&return_to=${encodeURIComponent(path)}`);
    const response = await get(`/auth/callback/re8ch?code=c&state=${state}`, cookie);
    assert.equal(response.headers.get('Location'), 'https://pilrs.org/', path);
    t.mock.restoreAll();
  }
});

test('a site only offers its own sources', async (t) => {
  source(t);
  assert.equal((await get('/auth/start?source=other', '', { site: 'https://stsil.com' })).status, 400);
  assert.deepEqual((await (await get('/auth/session', '', { site: 'https://stsil.com' })).json()).sources, ['re8ch']);
});

test('nobody signs in on an unknown site or without a key', async (t) => {
  source(t);
  for (const options of [{ site: 'https://evil.example' }, { site: 'https://constructor' }, { env: {} }, { env: { ...env, AUTH_COOKIE_KEY: 'AAAA' } }, { env: { ...env, AUTH_CLIENT_SECRETS: '{' } }]) {
    assert.equal((await get('/auth/session', '', options)).status, 503);
  }
  assert.equal((await get('/auth/other')).status, 404);
  assert.equal((await get('/auth/start', '', { site: 'http://pilrs.org' })).status, 400);
});

const forwarding = { ...sites, sites: { 'pilrs.org': { ...sites.sites['pilrs.org'], forward: [{ path: '/api/', to: 'https://api.example', source: 're8ch' }, { path: '/list', to: 'https://api.example', source: 'other' }] } } };

test('a service behind the site gets the token, and the browser never does', async (t) => {
  const seen = source(t);
  const { state, cookie } = await begin(seen);
  const back = await get(`/auth/callback/re8ch?code=c&state=${state}`, cookie, { sites: forwarding });
  assert.ok(back.headers.getSetCookie().every((value) => !value.includes('TOKEN')));
  assert.match(back.headers.getSetCookie()[2], /^__Host-access=.*HttpOnly; SameSite=Lax; Max-Age=3600$/);
  const both = jar(back);
  const [person, access] = both.split('; ');
  const ask = async (path, cookies, options = {}) => {
    seen.service = null;
    const response = await get(path, cookies, { sites: forwarding, ...options });
    return [response, seen.service?.headers.get('Authorization') ?? null];
  };
  const ours = { Origin: 'https://pilrs.org', 'Sec-Fetch-Site': 'same-origin' };

  let [response, token] = await ask('/api/a?b=1', both);
  assert.equal(token, 'Bearer TOKEN');
  assert.equal(seen.service.url, 'https://api.example/api/a?b=1');
  assert.equal(seen.service.headers.get('Cookie'), null);
  assert.equal(await response.text(), 'served');
  assert.equal(response.headers.get('Set-Cookie'), null);
  assert.equal(response.headers.get('Cache-Control'), 'private, no-store');

  [response, token] = await ask('/api/a', both, { method: 'POST', headers: ours, body: '{"x":1}' });
  assert.equal(token, 'Bearer TOKEN');
  assert.equal(await seen.service.text(), '{"x":1}');

  // Another site can neither write nor read as this person.
  for (const headers of [{}, { Origin: 'https://evil.example' }, { ...ours, 'Sec-Fetch-Site': 'cross-site' }]) {
    [response] = await ask('/api/a', both, { method: 'POST', headers });
    assert.equal(response.status, 403);
    assert.equal(seen.service, null);
  }
  for (const headers of [{ Origin: 'https://evil.example' }, { 'Sec-Fetch-Site': 'cross-site' }, { 'Sec-Fetch-Site': 'same-site' }]) {
    assert.equal((await ask('/api/a', both, { headers }))[1], null);
  }
  // Apps that bring their own token keep it, and need no page of this site.
  assert.equal((await ask('/api/a', both, { method: 'POST', headers: { Authorization: 'Bearer APP' } }))[1], 'Bearer APP');
  // Another site may ask the service what it allows.
  [response, token] = await ask('/api/a', both, { method: 'OPTIONS', headers: { Origin: 'https://mirror.example', 'Sec-Fetch-Site': 'cross-site' } });
  assert.equal(response.status, 200);
  assert.equal(token, null);
  const signedIn = async (cookies) => (await (await get('/auth/session', cookies, { sites: forwarding })).json()).user?.subject;
  assert.equal(await signedIn(both), 'u1');
  assert.equal(await signedIn(person), undefined);
  // Each source's token stays with that source's services, and both cookies are needed.
  assert.equal((await ask('/list', both))[1], null);
  assert.equal((await ask('/api/a', person))[1], null);
  assert.equal((await ask('/api/a', access))[1], null);
  assert.equal((await get('/listing', both, { sites: forwarding })).status, 404);

  const out = await get('/auth/logout', both, { sites: forwarding, method: 'POST', headers: ours });
  assert.match(out.headers.getSetCookie()[1], /^__Host-access=;.*Max-Age=0/);
});

test('a token that cannot be kept fails the sign-in instead of half working', async (t) => {
  for (const access of ['x'.repeat(4000), 'two words', '']) {
    const seen = source(t, { access });
    const { state, cookie } = await begin(seen);
    const response = await get(`/auth/callback/re8ch?code=c&state=${state}`, cookie, { sites: forwarding });
    assert.match(response.headers.get('Location'), /login=failed$/);
    assert.equal(jar(response), '');
    t.mock.restoreAll();
  }
});

test('the registry is complete and every site has its route', async () => {
  const settings = JSON.parse((await readFile(new URL('wrangler.jsonc', import.meta.url), 'utf8')).replace(/^\s*\/\/.*$/gm, ''));
  assert.deepEqual(settings.routes.map((route) => route.pattern).sort(), Object.entries(registry.sites)
    .flatMap(([host, { forward = [] }]) => ['/auth/', ...forward.map((rule) => rule.path)].map((path) => `${host}${path}${path.endsWith('/') ? '*' : ''}`)).sort());
  for (const [id, { owner, issuer: address }] of Object.entries(registry.sources)) {
    assert.match(id, /^[a-z0-9-]{1,32}$/);
    assert.ok(owner, id);
    assert.equal(new URL(address).protocol, 'https:', id);
  }
  for (const [host, site] of Object.entries(registry.sites)) {
    const { sources, defaultSource } = siteConfig(registry, env, host);
    assert.ok(sources[defaultSource], host);
    for (const [id, { clientId }] of Object.entries(sources)) assert.ok(registry.sources[id] && clientId, `${host} ${id}`);
    assert.equal(site.defaultSource, defaultSource);
    for (const { path, to, source } of site.forward ?? []) {
      assert.ok(path.startsWith('/') && path.length > 1 && !path.startsWith('/auth/'), `${host} ${path}`);
      assert.equal(to, new URL(to).origin);
      assert.ok(to.startsWith('https://') && sources[source], `${host} ${path}`);
    }
  }
});

test('linking requires opt-in, both issuers and a sealed proof', async () => {
  const host = 'pilrs.org';
  const request = (path, options) => new Request('https://' + host + path, options);
  assert.equal((await signIn(sites).fetch(request('/auth/link'), env)).status, 404);
  const enabled = { ...env, LINK_HOST: host, LINK_RPC_URL: 'https://registry.example/rpc', LINK_RPC_TOKEN: 'private' };
  assert.equal((await signIn(sites).fetch(request('/auth/link'), enabled)).status, 503);
  const worker = signIn({
    sources: { ...sites.sources, supabase: sites.sources.other },
    sites: { [host]: { defaultSource: 're8ch', clients: { re8ch: 'a', supabase: 'b' } } },
  });
  const page = await worker.fetch(request('/auth/link'), enabled);
  assert.equal(page.status, 200);
  assert.equal(page.headers.get('Cache-Control'), 'no-store');
  assert.doesNotMatch(await page.text(), /private|registry.example/);
  const post = (origin, body) => worker.fetch(request('/auth/link', { method: 'POST', headers: { Origin: origin }, body }), enabled);
  assert.equal((await post('https://other.example', 'action=start')).status, 403);
  assert.equal((await post('https://' + host, 'action=confirm&first_subject=a&second_subject=b')).status, 403);
});

test('every site signs in with RE8CH', async (t) => {
  source(t);
  for (const host of Object.keys(registry.sites)) {
    const id = 're8ch';
    const read = (path) => signIn(registry).fetch(new Request('https://' + host + path), env);
    assert.deepEqual(await (await read('/auth/session')).json(), { sources: [id], defaultSource: id, user: null });
    for (const query of ['?source=re8ch', '?source=' + id]) {
      const to = new URL((await read('/auth/start' + query)).headers.get('Location'));
      assert.equal(to.searchParams.get('redirect_uri'), `https://${host}/auth/callback/${id}`);
    }
  }
  assert.equal(registry.sources.biziops.keeps.issuer, registry.sources.re8ch.issuer);
});

test('a site moves to BiziOps and back without signing anyone out or changing their key', async (t) => {
  const main = sites.sources.re8ch.issuer;
  const broker = 'https://bzops.example';
  const before = { sources: { ...sites.sources, biziops: { owner: 'biziops', issuer: broker, keeps: { source: 're8ch', issuer: main } } },
    sites: { 'pilrs.org': { defaultSource: 're8ch', clients: { re8ch: 'pillars', biziops: 'pillars' }, closed: ['biziops'] } } };
  const after = cutover(before, 'pilrs.org');
  const user = async (cookies, state) => (await (await get('/auth/session', cookies, { sites: state })).json()).user;
  const login = async (state, id, claims) => {
    const seen = source(t, { claims });
    const response = await get('/auth/start?source=re8ch&return_to=/', '', { sites: state });
    const to = new URL(response.headers.get('Location'));
    assert.equal(to.searchParams.get('redirect_uri'), 'https://pilrs.org/auth/callback/' + id);
    seen.nonce = to.searchParams.get('nonce');
    const back = await get(`/auth/callback/${id}?code=c&state=${to.searchParams.get('state')}`, jar(response), { sites: state });
    t.mock.restoreAll();
    return jar(back);
  };
  const old = await login(before, 're8ch');
  const moved = await login(after, 'biziops', { iss: broker, idp_iss: main });
  for (const state of [before, after]) {
    assert.deepEqual((await user(old, state)).key, { source: 're8ch', subject: 'u1' });
    assert.deepEqual((await user(moved, state)).key, { source: 're8ch', subject: 'u1' });
  }
  assert.deepEqual((await (await get('/auth/session', '', { sites: after })).json()).sources, ['biziops']);
  // A token that does not name the original source, or names another one, signs nobody in.
  assert.equal(await login(after, 'biziops', { iss: broker }), '');
  assert.equal(await login(after, 'biziops', { iss: broker, idp_iss: 'https://other.example' }), '');
});

test('a service that checks ID tokens itself gets the ID token, and no other service does', async (t) => {
  const seen = source(t);
  const site = { ...sites.sites['pilrs.org'], forward: [
    { path: '/store/', to: 'https://api.example', source: 'other', idTokens: ['re8ch'] }, { path: '/api/', to: 'https://api.example', source: 'other' },
  ] };
  const taking = { ...sites, sites: { 'pilrs.org': site } };
  const { state, cookie } = await begin(seen);
  const cookies = jar(await get(`/auth/callback/re8ch?code=c&state=${state}`, cookie, { sites: taking }));
  const ours = { headers: { 'Sec-Fetch-Site': 'same-origin' }, sites: taking };
  await get('/store/x', cookies, ours);
  const [, body] = seen.service.headers.get('Authorization').slice(7).split('.');
  const claims = JSON.parse(Buffer.from(body, 'base64url'));
  assert.deepEqual([claims.sub, claims.aud], ['u1', 'pillars']);
  await get('/api/x', cookies, ours);
  assert.equal(seen.service.headers.get('Authorization'), null);
  await get('/store/x', cookies, { headers: { 'Sec-Fetch-Site': 'cross-site' }, sites: taking });
  assert.equal(seen.service.headers.get('Authorization'), null);
  // The session lasts as long as the token that it passes on.
  assert.equal((await (await get('/auth/session', cookies, { sites: taking })).json()).user.subject, 'u1');
  t.mock.method(Date, 'now', ((later) => () => later)(Date.now() + 400_000));
  assert.equal((await (await get('/auth/session', cookies, { sites: taking })).json()).user, null);
});

test('a secret of its own wins, and the others stay', () => {
  const config = siteConfig(sites, { ...env, AUTH_CLIENT_SECRET_PILRS_ORG_OTHER: 'new' }, 'pilrs.org');
  assert.deepEqual([config.sources.re8ch.secret, config.sources.other.secret], ['s:cret', 'new']);
});

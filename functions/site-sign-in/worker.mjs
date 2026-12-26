// Sign-in for product sites, on each site's own domain. The browser never sees a
// token: this Worker talks to the identity source and keeps who signed in, sealed in
// a cookie for that host. A site that names a service to forward to also keeps the
// access token there, sealed the same way, and only that service receives it. Every sign-in names its source. sites.json
// says which sites exist, which sources each one offers and who owns a source.
import registry from './sites.json' with { type: 'json' };

const attemptCookie = '__Host-sign-in';
const sessionCookie = '__Host-session';
const accessCookie = '__Host-access';
const attemptSeconds = 600;
const sessionSeconds = 12 * 3600;
const clockSkew = 60;
const discovered = new Map();
const encoder = new TextEncoder();

const toBase64url = (bytes) => btoa(String.fromCharCode(...new Uint8Array(bytes))).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
const fromBase64url = (text) => Uint8Array.from(atob(text.replace(/-/g, '+').replace(/_/g, '/')), (c) => c.charCodeAt(0));
const random = () => toBase64url(crypto.getRandomValues(new Uint8Array(32)));
const now = () => Math.floor(Date.now() / 1000);
const own = (object, key) => (Object.hasOwn(object, key) ? object[key] : undefined);

// Everything one request needs to know about its site, or null when it cannot sign anyone in.
// A source without a client secret is a public client, which PKCE protects.
export function siteConfig({ sources, sites }, env, host) {
  const site = own(sites, host);
  if (!site) return null;
  try {
    const secrets = own(JSON.parse(env.AUTH_CLIENT_SECRETS || '{}'), host) ?? {};
    const key = fromBase64url(env.AUTH_COOKIE_KEY);
    if (key.length !== 32) return null;
    return {
      host, origin: `https://${host}`, key, defaultSource: site.defaultSource, forward: site.forward ?? [],
      sources: Object.fromEntries(Object.entries(site.clients)
        .map(([id, clientId]) => [id, { issuer: sources[id].issuer, clientId, secret: own(secrets, id) }])),
    };
  } catch { return null; }
}

async function sealKey(config, use) {
  return crypto.subtle.importKey('raw', config.key, 'AES-GCM', false, [use]);
}

// The host and the purpose are authenticated too, so a cookie works on one site and for one thing.
const bound = (config, purpose) => encoder.encode(`${config.host} ${purpose}`);

async function seal(config, purpose, value) {
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const data = await crypto.subtle.encrypt({ name: 'AES-GCM', iv, additionalData: bound(config, purpose) },
    await sealKey(config, 'encrypt'), encoder.encode(JSON.stringify(value)));
  return `${toBase64url(iv)}.${toBase64url(data)}`;
}

async function unseal(config, purpose, request) {
  const found = (request.headers.get('Cookie') || '').split(/;\s*/).filter((part) => part.startsWith(`${purpose}=`));
  if (found.length !== 1) return null;
  try {
    const [iv, data] = found[0].slice(purpose.length + 1).split('.').map(fromBase64url);
    const plain = await crypto.subtle.decrypt({ name: 'AES-GCM', iv, additionalData: bound(config, purpose) },
      await sealKey(config, 'decrypt'), data);
    const value = JSON.parse(new TextDecoder().decode(plain));
    return value.exp > now() ? value : null;
  } catch { return null; }
}

const cookie = (name, value, seconds) => `${name}=${value}; Path=/; Secure; HttpOnly; SameSite=Lax; Max-Age=${seconds}`;

function answer(status, body, { location, cookies = [] } = {}) {
  const headers = new Headers({ 'Cache-Control': 'no-store', 'Referrer-Policy': 'no-referrer', 'X-Content-Type-Options': 'nosniff' });
  if (location) headers.set('Location', location);
  for (const value of cookies) headers.append('Set-Cookie', value);
  if (body !== null) headers.set('Content-Type', 'application/json');
  return new Response(body === null ? null : JSON.stringify(body), { status, headers });
}

async function getJson(url, options = {}) {
  const response = await fetch(url, { ...options, redirect: 'manual', signal: AbortSignal.timeout(10_000) });
  if (response.status !== 200) throw new Error(`the identity source answered ${response.status}`);
  return response.json();
}

async function discover(source) {
  const known = discovered.get(source.issuer);
  if (known?.until > now()) return known.found;
  const found = await getJson(`${source.issuer.replace(/\/$/, '')}/.well-known/openid-configuration`);
  if (found.issuer !== source.issuer) throw new Error('the discovery document names another issuer');
  for (const name of ['authorization_endpoint', 'token_endpoint', 'jwks_uri']) {
    if (new URL(found[name]).protocol !== 'https:') throw new Error(`${name} is not https`);
  }
  discovered.set(source.issuer, { found, until: now() + 3600 });
  return found;
}

const algorithms = {
  ES256: [{ name: 'ECDSA', namedCurve: 'P-256' }, { name: 'ECDSA', hash: 'SHA-256' }, 'EC'],
  RS256: [{ name: 'RSASSA-PKCS1-v1_5', hash: 'SHA-256' }, 'RSASSA-PKCS1-v1_5', 'RSA'],
};

async function verifyIdToken(token, source, endpoints, nonce) {
  const [head, body, signature] = token.split('.');
  const parse = (part) => JSON.parse(new TextDecoder().decode(fromBase64url(part)));
  const header = parse(head);
  const algorithm = own(algorithms, header.alg);
  if (!algorithm) throw new Error('the ID token uses another algorithm');
  const { keys } = await getJson(endpoints.jwks_uri);
  const jwk = keys.find((key) => key.kid === header.kid && key.kty === algorithm[2]);
  if (!jwk) throw new Error('the ID token names an unknown key');
  const { kty, crv, x, y, n, e } = jwk;
  const key = await crypto.subtle.importKey('jwk', { kty, crv, x, y, n, e }, algorithm[0], false, ['verify']);
  if (!await crypto.subtle.verify(algorithm[1], key, fromBase64url(signature), encoder.encode(`${head}.${body}`))) throw new Error('the ID token has a wrong signature');
  const claims = parse(body);
  const audience = [claims.aud].flat();
  if (claims.iss !== source.issuer) throw new Error('the ID token comes from another issuer');
  if (!audience.includes(source.clientId) || (audience.length > 1 && claims.azp !== source.clientId)) throw new Error('the ID token is for another client');
  if (!(claims.exp > now() - clockSkew)) throw new Error('the ID token has expired');
  if (claims.nonce !== nonce) throw new Error('the ID token belongs to another sign-in');
  if (typeof claims.sub !== 'string' || !claims.sub) throw new Error('the ID token names nobody');
  return claims;
}

function returnPath(site, value) {
  try {
    const url = new URL(value || '/', site);
    return url.origin === site && !url.pathname.startsWith('/auth/') ? url.pathname : '/';
  } catch { return '/'; }
}

const redirectUri = (config, id) => `${config.origin}/auth/callback/${id}`;
const failed = (config, back) => `${config.origin}${back}?login=failed`;

async function start(config, url) {
  const back = returnPath(config.origin, url.searchParams.get('return_to'));
  const id = url.searchParams.get('source');
  if (!id) {
    const named = new URLSearchParams({ source: config.defaultSource, return_to: back });
    return answer(302, null, { location: `${config.origin}/auth/start?${named}` });
  }
  const source = own(config.sources, id);
  if (!source) return answer(400, { error: 'unknown_source' });
  let endpoints;
  try { endpoints = await discover(source); } catch (error) {
    console.error('sign-in cannot start', id, error.message);
    return answer(302, null, { location: failed(config, back) });
  }
  const attempt = { source: id, back, state: random(), nonce: random(), verifier: random(), exp: now() + attemptSeconds };
  const challenge = toBase64url(await crypto.subtle.digest('SHA-256', encoder.encode(attempt.verifier)));
  const location = new URL(endpoints.authorization_endpoint);
  for (const [name, value] of Object.entries({
    response_type: 'code', client_id: source.clientId, redirect_uri: redirectUri(config, id), scope: 'openid profile email',
    state: attempt.state, nonce: attempt.nonce, code_challenge: challenge, code_challenge_method: 'S256',
  })) location.searchParams.set(name, value);
  return answer(302, null, { location: location.href, cookies: [cookie(attemptCookie, await seal(config, attemptCookie, attempt), attemptSeconds)] });
}

async function callback(config, request, url, id) {
  const attempt = await unseal(config, attemptCookie, request);
  const forget = cookie(attemptCookie, '', 0);
  const query = url.searchParams;
  const source = own(config.sources, id);
  // The source comes from the sealed cookie; the address and the answer must agree with it.
  if (!attempt || !source || attempt.source !== id || query.get('state') !== attempt.state ||
      (query.has('iss') && query.get('iss') !== source.issuer)) {
    return answer(302, null, { location: failed(config, '/'), cookies: [forget] });
  }
  try {
    if (!query.get('code')) throw new Error('no code');
    const endpoints = await discover(source);
    const { secret } = source;
    const credentials = secret && btoa([source.clientId, secret].map(encodeURIComponent).join(':'));
    const token = await getJson(endpoints.token_endpoint, {
      method: 'POST',
      headers: { ...(secret && { Authorization: `Basic ${credentials}` }), 'Content-Type': 'application/x-www-form-urlencoded' },
      body: new URLSearchParams({ grant_type: 'authorization_code', code: query.get('code'), redirect_uri: redirectUri(config, id), code_verifier: attempt.verifier, ...(!secret && { client_id: source.clientId }) }).toString(),
    });
    const claims = await verifyIdToken(token.id_token, source, endpoints, attempt.nonce);
    const text = (value) => (typeof value === 'string' ? value.slice(0, 200) : null);
    const session = {
      source: id, issuer: source.issuer, subject: claims.sub, name: text(claims.name),
      email: claims.email_verified === true ? text(claims.email) : null, exp: now() + sessionSeconds,
    };
    const cookies = [forget, cookie(sessionCookie, await seal(config, sessionCookie, session), sessionSeconds)];
    if (config.forward.some((rule) => rule.source === id)) cookies.push(await accessTokenCookie(config, id, session, token));
    return answer(302, null, { location: config.origin + attempt.back, cookies });
  } catch (error) {
    console.error('sign-in failed', id, error.message);
    return answer(302, null, { location: failed(config, attempt.back), cookies: [forget] });
  }
}

async function accessTokenCookie(config, id, { issuer, subject }, token) {
  const seconds = Math.min(Number(token.expires_in) || 0, sessionSeconds);
  if (typeof token.access_token !== 'string' || !/^[\x21-\x7e]+$/.test(token.access_token) || seconds <= 0) throw new Error('no usable access token');
  const value = cookie(accessCookie, await seal(config, accessCookie, { source: id, issuer, subject, token: token.access_token, exp: now() + seconds }), seconds);
  // Browsers drop a larger cookie without a word.
  if (value.length > 4096) throw new Error('the access token does not fit in a cookie');
  return value;
}

// A source that was removed or replaced no longer vouches for anyone.
async function vouched(config, purpose, request) {
  const value = await unseal(config, purpose, request);
  return value && own(config.sources, value.source)?.issuer === value.issuer ? value : null;
}

// Passes a request on to the service behind this site. The person's token goes along only
// when a page of this site asked, and only to a service of the source that issued it.
// A caller that brings its own token keeps it.
async function forward(config, request, url, rule) {
  const headers = new Headers(request.headers);
  headers.delete('Cookie');
  // A preflight carries nobody's identity; the service answers it for the pages that it allows.
  if (!headers.has('Authorization') && request.method !== 'OPTIONS') {
    const reading = ['GET', 'HEAD'].includes(request.method);
    const from = request.headers.get('Origin');
    const site = request.headers.get('Sec-Fetch-Site');
    const ours = (from ? from === config.origin : reading) && (!site || site === 'same-origin' || (reading && site === 'none'));
    if (!reading && !ours) return answer(403, { error: 'wrong_origin' });
    const [person, access] = await Promise.all([vouched(config, sessionCookie, request), vouched(config, accessCookie, request)]);
    if (ours && person && access?.source === rule.source && person.source === access.source && person.subject === access.subject) {
      headers.set('Authorization', `Bearer ${access.token}`);
    }
  }
  let response;
  try {
    response = await fetch(new Request(rule.to + url.pathname + url.search, { method: request.method, headers, body: request.body, redirect: 'manual', ...(request.body && { duplex: 'half' }) }));
  } catch (error) {
    console.error('the service did not answer', rule.to, error.message);
    return answer(502, { error: 'service_unavailable' });
  }
  const passed = new Response(response.body, response);
  passed.headers.delete('Set-Cookie');
  if (headers.has('Authorization')) passed.headers.set('Cache-Control', 'private, no-store');
  return passed;
}

async function session(config, request) {
  let value = await vouched(config, sessionCookie, request);
  // Where a service needs the token, nobody is signed in without it: the page then starts again.
  if (value && config.forward.some((rule) => rule.source === value.source)) {
    const access = await vouched(config, accessCookie, request);
    if (access?.source !== value.source || access.subject !== value.subject) value = null;
  }
  return answer(200, {
    sources: Object.keys(config.sources), defaultSource: config.defaultSource,
    user: value ? { source: value.source, subject: value.subject, name: value.name, email: value.email } : null,
  });
}

export const signIn = (sites) => ({
  async fetch(request, env) {
    const url = new URL(request.url);
    const returning = /^\/auth\/callback\/([a-z0-9-]{1,32})$/.exec(url.pathname);
    const rule = own(sites.sites, url.host)?.forward?.find(({ path }) => (path.endsWith('/') ? url.pathname.startsWith(path) : url.pathname === path));
    if (!rule && !returning && !['/auth/start', '/auth/session', '/auth/logout'].includes(url.pathname)) return answer(404, { error: 'not_found' });
    if (url.protocol !== 'https:') return answer(400, { error: 'https_required' });
    const config = siteConfig(sites, env, url.host);
    if (!config) return answer(503, { error: 'sign_in_not_configured' });
    if (rule) return forward(config, request, url, rule);
    const method = url.pathname === '/auth/logout' ? 'POST' : 'GET';
    if (request.method !== method) return answer(405, { error: 'method_not_allowed' });
    if (returning) return callback(config, request, url, returning[1]);
    if (url.pathname === '/auth/start') return start(config, url);
    if (url.pathname === '/auth/session') return session(config, request);
    if (request.headers.get('Origin') !== config.origin) return answer(403, { error: 'wrong_origin' });
    return answer(204, null, { cookies: [cookie(sessionCookie, '', 0), cookie(accessCookie, '', 0)] });
  },
});

export default signIn(registry);

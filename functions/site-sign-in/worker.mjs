// Sign-in for product sites, on each site's own domain. The browser never sees a
// token: this Worker talks to the identity source and keeps who signed in, sealed in
// a cookie for that host. A site that names a service to forward to also keeps the
// access token there, sealed the same way, and only that service receives it. Every sign-in names its source. sites.json
// says which sites exist, which sources each one offers and who owns a source.
import { chooseLogin, firebasePage, jwks, toolkit } from './provider.mjs';
import registry from './sites.json' with { type: 'json' };

import { registryFor, linkPage } from './link.mjs';

const proofCookie = '__Host-link';
const clearProof = () => cookie(proofCookie, '', 0);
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

// The secret that one source gave one site, such as AUTH_CLIENT_SECRET_STSIL_COM_GOOGLE. Setting it touches no other site.
const secretName = (host, id) => `AUTH_CLIENT_SECRET_${`${host}_${id}`.toUpperCase().replace(/[^A-Z0-9]/g, '_')}`;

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
      // A closed source starts no new sign-in, but the sessions it already vouched for stay valid.
      closed: site.closed ?? [],
      sources: Object.fromEntries(Object.entries(site.clients)
        .map(([id, clientId]) => [id, { issuer: sources[id].issuer, keeps: sources[id].keeps, clientId, secret: env[secretName(host, id)] ?? own(secrets, id) }])),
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
    return url.origin === site && !url.pathname.startsWith('//') && !url.pathname.startsWith('/auth/') ? url.pathname : '/';
  } catch { return '/'; }
}

const redirectUri = (config, id) => `${config.origin}/auth/callback/${id}`;
const failed = (config, back) => `${config.origin}${back}?login=failed`;

async function start(config, url, link, pinned=false) {
  const back = returnPath(config.origin, url.searchParams.get('return_to'));
  let id = url.searchParams.get('source');
  // An old link to a closed source, or a tab from before a switch, uses the default instead.
  if (!link && config.closed.includes(id)) {
    id = config.defaultSource;
    url.searchParams.set('source', id);
  }
  if (config.firebaseKey && !link && !pinned && (!id || id === 're8ch' || id === 'auto')) {
    const decision = await chooseLogin(config);
    if (decision === '-') return answer(503, {error:'providers_unavailable'});
    url.searchParams.set('source',decision === 'F' ? 'firebase' : 're8ch');
  }
  if (!id && !config.firebaseKey) {
    const named = new URLSearchParams({ source: config.defaultSource, return_to: back });
    return answer(302, null, { location: `${config.origin}/auth/start?${named}` });
  }
  id = url.searchParams.get('source');
  if (id === 'firebase') {
    if (!config.firebaseKey) return answer(400,{error:'unknown_source'});
    const attempt = {source:id, link, back, state:random(), issued:now(), exp:now()+300};
    return firebasePage(config.firebaseKey,attempt.state,random(),
      cookie(attemptCookie,await seal(config,attemptCookie,attempt),300));
  }
  const source = own(config.sources, id);
  if (!source) return answer(400, { error: 'unknown_source' });
  let endpoints;
  try { endpoints = await discover(source); } catch (error) {
    console.error('sign-in cannot start', id, error.message);
    return answer(302, null, { location: failed(config, back) });
  }
  const attempt = { link, source: id, back, state: random(), nonce: random(), verifier: random(), exp: now() + attemptSeconds };
  const challenge = toBase64url(await crypto.subtle.digest('SHA-256', encoder.encode(attempt.verifier)));
  const location = new URL(endpoints.authorization_endpoint);
  for (const [name, value] of Object.entries({
    response_type: 'code', client_id: source.clientId, redirect_uri: redirectUri(config, id), scope: 'openid profile email',
    state: attempt.state, nonce: attempt.nonce, code_challenge: challenge, code_challenge_method: 'S256',
  })) location.searchParams.set(name, value);
  return answer(302, null, { location: location.href, cookies: [cookie(attemptCookie, await seal(config, attemptCookie, attempt), attemptSeconds)] });
}

const interactionId = attempt => /^\/interaction\/([\w-]+)\/finish$/.exec(attempt.back)?.[1];

async function firebaseCallback(config, request) {
  if (!config.firebaseKey || request.method !== 'POST' || request.headers.get('Origin') !== config.origin)
    return answer(403,{error:'firebase_origin'});
  const attempt = await unseal(config,attemptCookie,request);
  const forget = cookie(attemptCookie,'',0);
  const form = new URLSearchParams(await request.text());
  if (attempt?.source !== 'firebase' || attempt.state !== form.get('state'))
    return answer(403,{error:'invalid_attempt'});
  const source = config.sources.firebase;
  const token = form.get('idToken');
  let c;
  try {
    if (!token || token.length > 8192 || token.split('.').length !== 3 ||
        JSON.parse(new TextDecoder().decode(fromBase64url(token.split('.')[0]))).alg !== 'RS256') throw Error();
    c = await verifyIdToken(token,source,{jwks_uri:jwks},undefined);
    if (c.aud !== source.clientId || c.sub.length > 128 || !Number.isInteger(c.exp) || c.exp <= now() ||
        !Number.isInteger(c.iat) || c.iat > now()+clockSkew || !Number.isInteger(c.auth_time) ||
        c.auth_time < attempt.issued-clockSkew || c.auth_time > now()+clockSkew ||
        c.firebase?.sign_in_provider !== 'password' || c.firebase.tenant) throw Error();
    const data = await getJson(toolkit+'accounts:lookup?key='+encodeURIComponent(config.firebaseKey), {
      method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({idToken:token})});
    const user = data.users?.[0];
    if (user?.localId !== c.sub || user.disabled || Number(user.validSince) > c.auth_time) throw Error();
  } catch { return answer(401,{error:'invalid_firebase_login'},{cookies:[forget]}); }
  const account = { issuer:source.issuer,subject:c.sub,email:c.email_verified === true ? c.email : null };
  if (attempt.link) {
    const {first, exp, target} = attempt.link;
    if (!first || target !== 'firebase' || exp <= now() || first.issuer !== config.sources.re8ch.issuer)
      return answer(403,{error:'invalid_link'});
    const proof={first,second:account,exp,ticket:random()};
    return answer(303,null,{location:config.origin+'/auth/link',cookies:[forget,
      cookie(proofCookie,await seal(config,proofCookie,proof),exp-now())]});
  }
  const gid=await config.registry('resolve_identity',{provider:account.issuer,account:c.sub});
  if (!gid) return answer(403,{error:'unlinked_firebase_account'},{cookies:[forget]});
  const exp=Math.min(c.exp,now()+sessionSeconds);
  const value={...account,interaction:interactionId(attempt),source:'firebase',name:null,exp,linkedId:gid};
  return answer(303,null,{location:config.origin+attempt.back,cookies:[forget, cookie(accessCookie,'',0),
    cookie(sessionCookie,await seal(config,sessionCookie,value),exp-now())]});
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
    // An issuer in front of another source must say whose subject it passes on.
    if (source.keeps && claims.idp_iss !== source.keeps.issuer) throw new Error('the ID token does not name the original source');
    const text = (value) => (typeof value === 'string' ? value.slice(0, 200) : null);
    const session = {
      interaction:interactionId(attempt),source: id, issuer: source.issuer, subject: claims.sub, name: text(claims.name),
      email: claims.email_verified === true ? text(claims.email) : null, exp: now() + sessionSeconds,
    };
    if (attempt.link) {
      const { first, exp } = attempt.link;
      if (!config.registry || exp <= now() || id !== (first ? attempt.link.target : 're8ch'))
        throw new Error('invalid linking attempt');
      const account = { issuer: session.issuer, subject: session.subject, email: session.email };
      if (!first) {
        const target=attempt.link.target;
        return start(config,new URL('/auth/start?source='+target,config.origin),{first:account,exp,target});
      }
      const proof = { first, second: account, ticket: random(), exp };
      return answer(303, null, { location: config.origin + '/auth/link',
        cookies: [forget, cookie(proofCookie, await seal(config, proofCookie, proof), exp - now())] });
    }
    const cookies = [forget, cookie(sessionCookie, await seal(config, sessionCookie, session), sessionSeconds)];
    if (config.forward.some((rule) => takesIdToken(rule, id))) {
      cookies.push(await accessTokenCookie(config, id, session, { access_token: token.id_token, expires_in: Math.floor(claims.exp - now()) }));
    } else if (config.forward.some((rule) => rule.source === id) || (config.host==='bzops.net' && id==='re8ch')) cookies.push(await accessTokenCookie(config, id, session, token));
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

// What a service behind this site is given: the access token of its own source, or the ID token of a source that it
// checks itself (idTokens). An ID token names one person and one client, and opens nothing at the source.
const takesIdToken = (rule, id) => rule.idTokens?.includes(id) ?? false;
const takes = (rule, id) => rule.source === id || takesIdToken(rule, id);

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
    if (ours && person && access && takes(rule, access.source) && person.source === access.source && person.subject === access.subject) {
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

async function linkAccounts(config, request) {
  const pageFor = (proof,message,status) => linkPage(proof,message,status,config.sources);
  const proof = await unseal(config, proofCookie, request);
  if (request.method === 'GET') return pageFor(proof);
  if (request.method !== 'POST') return answer(405, { error: 'method_not_allowed' });
  if (request.headers.get('Origin') !== config.origin) return answer(403, { error: 'wrong_origin' });
  const form = new URLSearchParams(await request.text());
  const action = form.get('action');
  if (action === 'start' || action === 'firebase') {
    const target=action === 'firebase' ? 'firebase' : 'supabase';
    if (!config.sources[target]) return answer(400,{error:'unknown_source'});
    const response = await start(config, new URL('/auth/start?source=re8ch', config.origin),
      { target, exp: now() + 300 });
    response.headers.append('Set-Cookie', clearProof());
    return response;
  }
  if (!proof || proof.ticket !== form.get('ticket') ||
      proof.first.issuer !== config.sources.re8ch.issuer || ![config.sources.supabase?.issuer,config.sources.firebase?.issuer].includes(proof.second.issuer))
    return pageFor(null, '验证已失效，请重新开始。', 403);
  let page;
  if (action === 'cancel') page = pageFor(null, '已取消绑定。');
  else if (action === 'confirm') {
    const id = await config.registry('link_identity', {
      first_issuer: proof.first.issuer, first_subject: proof.first.subject,
      second_issuer: proof.second.issuer, second_subject: proof.second.subject,
    });
    page = id ? pageFor(null, '绑定成功 · ' + id) : pageFor(null, '账号已有其他绑定，未做更改。', 409);
  } else return answer(400, { error: 'unknown_action' });
  page.headers.append('Set-Cookie', clearProof());
  return page;
}

async function session(config, request) {
  let value = await vouched(config, sessionCookie, request);
  // Where a service needs the token, nobody is signed in without it: the page then starts again.
  if (value && config.forward.some((rule) => takes(rule, value.source))) {
    const access = await vouched(config, accessCookie, request);
    if (access?.source !== value.source || access.subject !== value.subject) value = null;
  }
  const identity = value && config.registry ? { globalId: await config.registry('resolve_identity',
    { provider: value.issuer, account: value.subject }) } : {};
  if (value?.source === 'firebase' && (!identity.globalId || identity.globalId !== value.linkedId)) value=null;
  return answer(200, {
    sources: Object.keys(config.sources).filter((id) => !config.closed.includes(id)), defaultSource: config.defaultSource,
    user: value ? { ...identity, interaction:value.interaction, source: value.source, subject: value.subject,
      // The key of a person. It is the same before and after a site moves to an issuer that keeps subjects.
      key: { source: config.sources[value.source].keeps?.source ?? value.source, subject: value.subject }, name: value.name, email: value.email } : null,
  });
}

export const signIn = (sites) => ({
  async fetch(request, env) {
    const url = new URL(request.url);
    const returning = /^\/auth\/callback\/([a-z0-9-]{1,32})$/.exec(url.pathname);
    const rule = own(sites.sites, url.host)?.forward?.find(({ path }) => (path.endsWith('/') ? url.pathname.startsWith(path) : url.pathname === path));
    if (!rule && !returning && !['/auth/link', '/auth/start', '/auth/session', '/auth/logout'].includes(url.pathname)) return answer(404, { error: 'not_found' });
    if (url.protocol !== 'https:') return answer(400, { error: 'https_required' });
    const config = siteConfig(sites, env, url.host);
    if (!config) return answer(503, { error: 'sign_in_not_configured' });
    if (rule) return forward(config, request, url, rule);
    try {
      config.registry = registryFor(config, env);
      const f=config.sources.firebase;
      if (f) {
        if (!config.registry || !env.FIREBASE_WEB_API_KEY || !/^[0-9]{5,20}$/.test(env.FIREBASE_PROJECT_NUMBER) || config.defaultSource !== 're8ch' ||
            f.issuer !== 'https://securetoken.google.com/'+f.clientId ||
            !/^[a-z][a-z0-9-]{4,28}[a-z0-9]$/.test(f.clientId) || config.forward.some(x=>x.source==='firebase'))
          return answer(503,{error:'firebase_not_configured'});
        config.firebaseKey=env.FIREBASE_WEB_API_KEY; config.firebaseNumber=env.FIREBASE_PROJECT_NUMBER;
      }
      if (returning?.[1]==='firebase') return await firebaseCallback(config,request);
      if (url.pathname === '/auth/link') return config.registry ? await linkAccounts(config, request) : answer(404, { error: 'not_found' });
      if (url.pathname === '/auth/session' && request.method === 'GET') return await session(config, request);
    } catch { return answer(503, { error: 'registry_unavailable' }); }
    const method = url.pathname === '/auth/logout' ? 'POST' : 'GET';
    if (request.method !== method) return answer(405, { error: 'method_not_allowed' });
    if (returning) return callback(config, request, url, returning[1]);
    if (url.pathname === '/auth/start') return start(config, url, null, config.host==='bzops.net' && url.searchParams.get('pinned')==='1');
    if (request.headers.get('Origin') !== config.origin) return answer(403, { error: 'wrong_origin' });
    return answer(204, null, { cookies: [cookie(sessionCookie, '', 0), cookie(accessCookie, '', 0), ...(config.registry ? [clearProof(), cookie(attemptCookie, '', 0)] : [])] });
  },
});

export default signIn(registry);

// Broker-only helper. No HTTP handler exposes upstream bearer credentials.
export async function delegatedAccess(sites,env,host,headers) {
  const config=siteConfig(sites,env,host);
  const request=new Request(config.origin,{headers});
  const person=await vouched(config,sessionCookie,request);
  const access=await vouched(config,accessCookie,request);
  if (!person || person.source!=='re8ch' || access?.source!==person.source ||
      access.subject!==person.subject) return null;
  return {token:access.token,exp:access.exp};
}

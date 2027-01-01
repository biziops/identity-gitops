// The account hub of bzops.net. It is a public client of every identity provider it uses.
// site/src/sign-in.json says which providers a page accepts: one source, or a federation.
//   domain   a provider behind the issuer on this origin, https://bzops.net
//   issuer   a provider that the browser talks to directly, as in the open protocol
//            (biziops/bifurcate docs/protocol/v0.md)
//   *        any provider of the second kind, typed by the person
// A person is the pair of issuer and subject; accounts of two providers are never merged here.
// The token can only read and stays in memory. The tab remembers which provider signed the person in
// and what this page showed, so that a reload shows it at once while it asks the provider again.
// Signing in opens a small window, and this page stays where it is. Where no window can open, the
// whole page goes to the provider and comes back.
import * as oauth from './vendor/oauth4webapi-3.8.9.js';

const CLIENT = 'bzops-web', ISSUER = 'https://bzops.net', REDIRECT = 'https://bzops.net/';
const ANY = '*', DOCUMENT = 'https://bzops.net/client.json';
const SIGNED_IN = 'bzops.signed-in', PENDING = 'bzops.pending', ANSWER = 'bzops.answer', KNOWN = 'bzops.known';
const t = JSON.parse(document.getElementById('texts').textContent);
const { providers, pages: accepted } = JSON.parse(document.getElementById('sign-in-sources').textContent);
const lang = document.documentElement.lang;
const $ = id => document.getElementById(id);
const all = selector => document.querySelectorAll(selector);
const pages = ['home', 'account', 'apps', 'usage', 'connect', 'apis', 'deploy'];
// Addresses of the former home page.
const aliases = { customers: 'deploy', modules: 'apis' };

const take = key => { try { const v = sessionStorage.getItem(key); sessionStorage.removeItem(key); return v; } catch { return null; } };
let session = null, busy = '', waiting = null, error = '', apps = null, usage = null;
const options = () => ({ signal: AbortSignal.timeout(15000) });

function node(tag, text, ...children) {
  const el = document.createElement(tag);
  if (text != null) el.textContent = text;
  el.append(...children);
  return el;
}
const when = value => new Date(value).toLocaleString(lang, { dateStyle: 'medium', timeStyle: 'short' });
const utc = value => new Date(value).toLocaleString(lang, { dateStyle: 'medium', timeStyle: 'short', timeZone: 'UTC' });

function table(head, rows) {
  const line = (tag, cells) => node('tr', null, ...cells.map((cell, i) => {
    const el = node(tag);
    if (tag === 'td') el.dataset.label = head[i];
    el.append(cell);
    return el;
  }));
  return node('table', null, node('thead', null, line('th', head)), node('tbody', null, ...rows.map(row => line('td', row))));
}

// A long list scrolls inside its card, and the page stays short.
function scroll(content) {
  const box = node('div', null, content);
  box.className = content.tagName === 'TABLE' ? 'table tall' : 'tall';
  box.tabIndex = 0;
  return box;
}

// --- sign-in ---
class Refused extends Error { constructor(text) { super(text); this.text = text; } }
const clientKey = issuer => 'bzops.client:' + issuer;
const stored = key => { try { return localStorage.getItem(key); } catch { return null; } };
const store = (key, value) => { try { value ? localStorage.setItem(key, value) : localStorage.removeItem(key); } catch { /* blocked */ } };

// The provider that the configuration or the person names, as { source, issuer, client, domain }.
function named(source) {
  const { domain, issuer, client } = providers[source];
  return domain ? { source, issuer: ISSUER, client: CLIENT, domain } : { source, issuer, client };
}
function typed(text, client) {
  let url;
  try { url = new URL(/^[a-z]+:\/\//i.test(text) ? text : 'https://' + text); } catch { throw new Refused(t.e_provider); }
  if (url.protocol !== 'https:' || url.username || url.password || url.search || url.hash) throw new Refused(t.e_provider);
  const known = accepted[current()]?.find(source => source !== ANY && url.pathname === '/' &&
    (providers[source].domain === url.host || named(source).issuer === url.origin));
  return known ? named(known) : { source: ANY, issuer: url.href, client };
}

const discovered = new Map();
const plain = issuer => issuer.replace(/\/$/, '');
function discover(issuer) {
  const at = plain(issuer);
  if (!discovered.has(at)) discovered.set(at, read().catch(reason => { discovered.delete(at); throw reason; }));
  return discovered.get(at);
  async function read() {
    try {
      // The document may be cached for hours; always check that the copy is current.
      const response = await fetch(at + '/.well-known/openid-configuration',
        { credentials: 'omit', redirect: 'error', cache: 'no-cache', ...options() });
      const name = (await response.clone().json()).issuer;
      // It must name the address it was read from. Only a final slash may differ.
      if (plain(name) !== at) throw Error('another issuer');
      const as = await oauth.processDiscoveryResponse(new URL(name), response);
      if (![as.authorization_endpoint, as.token_endpoint, as.jwks_uri].every(url => new URL(url).protocol === 'https:') ||
          !as.code_challenge_methods_supported?.includes('S256')) throw Error('unsupported');
      return as;
    } catch (reason) { console.warn('Provider:', reason.message); throw new Refused(at === ISSUER ? t.e_failed : t.e_provider); }
  }
}

// RFC 9207 `iss` tells this page which provider answered. A provider without it gets a redirect
// address of its own, so that its answer cannot pass for another provider's.
async function redirectFor(as) {
  if (as.issuer === ISSUER || as.authorization_response_iss_parameter_supported) return REDIRECT;
  return REDIRECT + '?idp=' + (await oauth.calculatePKCECodeChallenge(as.issuer)).slice(0, 16);
}

function scopeFor(as) {
  if (as.issuer === ISSUER) return 'openid profile email bifurcate.read';
  const known = as.scopes_supported;
  return ['openid', ...(!known || known.includes('profile') ? ['profile'] : []),
    ...(known?.includes('bifurcate.read') ? ['bifurcate.read'] : [])].join(' ');
}

async function clientFor(as, client, redirect) {
  const known = client || stored(clientKey(as.issuer));
  if (known) return known;
  if (as.client_id_metadata_document_supported && as.authorization_response_iss_parameter_supported) return DOCUMENT;
  try {
    const response = await oauth.dynamicClientRegistrationRequest(as, { client_name: 'BiziOps', client_uri: REDIRECT,
      redirect_uris: [redirect], grant_types: ['authorization_code'], response_types: ['code'],
      token_endpoint_auth_method: 'none', scope: scopeFor(as) }, options());
    return (await oauth.processDynamicClientRegistrationResponse(response)).client_id;
  } catch (reason) {
    console.warn('No client ID:', reason.cause?.body?.error_description || reason.error_description || reason.message);
    for (const el of all('[for=client], #client')) el.hidden = false;
    $('client').required = true;
    openOther(true);
    throw new Refused(t.e_client.replace('{address}', () => redirect));
  }
}

async function prepare(to, silent) {
  const as = await discover(to.issuer);
  // An issuer that does not know this site yet: the same account opens there.
  if (as.issuer === ISSUER && as.biziops_hub_client !== CLIENT) return { url: 'https://bifurc.org/app/' };
  const redirect = await redirectFor(as), client = await clientFor(as, to.client, redirect);
  const pending = { source: to.source, issuer: as.issuer, client, redirect, verifier: oauth.generateRandomCodeVerifier(),
    state: oauth.generateRandomState(), nonce: oauth.generateRandomNonce(), page: location.pathname + '#' + current() };
  const url = new URL(as.authorization_endpoint);
  for (const [key, value] of Object.entries({ client_id: client, redirect_uri: redirect, response_type: 'code',
    scope: scopeFor(as), state: pending.state, nonce: pending.nonce,
    ...(silent ? { prompt: 'none' } : to.domain && { bz_domain: to.domain }),
    code_challenge: await oauth.calculatePKCECodeChallenge(pending.verifier), code_challenge_method: 'S256' })) url.searchParams.set(key, value);
  return { pending, url: url.href };
}

// A phone shows a window as another tab, so there the page itself goes to the provider.
function openWindow() {
  if (!matchMedia('(min-width: 700px) and (pointer: fine)').matches) return null;
  // The new window gets a copy of this tab's storage. boot.js tells the two apart by this entry.
  take(PENDING);
  const width = 480, height = 720;
  const left = Math.round(screenX + Math.max(0, (outerWidth - width) / 2)), top = Math.round(screenY + Math.max(0, (outerHeight - height) / 2));
  const win = window.open('', 'bzops-sign-in', `popup,width=${width},height=${height},left=${left},top=${top}`);
  try {
    const style = getComputedStyle(document.documentElement);
    win.document.title = t.signin_title;
    win.document.body.textContent = t.busy;
    win.document.body.style.cssText = `margin:40vh 24px;text-align:center;font:${style.font};color:${style.color};background:${style.backgroundColor}`;
  } catch { /* blocked, or it shows a provider already */ }
  return win;
}

// Ends the waiting for a window, whatever came of it.
function stopWaiting() {
  clearInterval(waiting?.timer);
  waiting?.win?.close();
  waiting = null;
}

async function signIn(choose) {
  let to;
  try { to = choose(); } catch (reason) { error = reason.text || t.e_failed; render(); return; }
  if (waiting?.pending && waiting.source === to.source && to.source !== ANY && !waiting.win.closed) { waiting.win.focus(); return; }
  stopWaiting();
  // A browser opens a window only right after a click. A typed address is checked first, so that a
  // mistake does not flash a window.
  const mine = waiting = { source: to.source, win: to.source === ANY ? null : openWindow() };
  error = ''; render();
  try {
    const { pending, url } = await prepare(to);
    if (waiting !== mine) return;
    if (pending && to.source === ANY) mine.win = openWindow();
    if (!pending || !mine.win) {
      stopWaiting();
      if (pending) sessionStorage.setItem(PENDING, JSON.stringify(pending));
      busy = t.busy; render();
      location.assign(url);
      return;
    }
    mine.pending = pending;
    mine.win.location.replace(url);
    mine.win.focus();
    // Closing the window is a way to cancel. The answer may still be on its way for a moment.
    let closed = 0;
    mine.timer = setInterval(() => { if (mine.win.closed && ++closed > 2) { stopWaiting(); render(); } }, 400);
  } catch (reason) {
    console.warn('Sign-in:', reason.name);
    if (waiting !== mine) return;
    stopWaiting(); error = reason.text || t.e_failed; render();
  }
}

const channel = 'BroadcastChannel' in window ? new BroadcastChannel('bzops.sign-in') : null;
if (channel) channel.onmessage = async ({ data }) => {
  if (data?.signedOut && session?.as.issuer === ISSUER) { drop(); return; }
  const mine = waiting;
  if (!data?.answer || !mine?.pending || new URLSearchParams(data.answer).get('state') !== mine.pending.state) return;
  clearInterval(mine.timer);
  mine.win.close();
  await complete(data.answer, mine.pending);
  if (waiting === mine) waiting = null;
  render(); load();
};

// Asks the provider again without showing anything. Our own issuer is on this origin and answers a
// request in the background; another provider only answers the page itself.
async function resume(to, quiet) {
  const shown = restore(to);
  busy = shown ? '' : t.busy; render();
  try {
    const { pending, url } = await prepare(to, true);
    if (!pending) throw Error('unknown site');
    if (pending.issuer !== ISSUER) {
      sessionStorage.setItem(PENDING, JSON.stringify(pending));
      location.replace(url);
      return;
    }
    const response = await fetch(url, { cache: 'no-store', ...options() });
    // The person may have signed out in the meantime.
    if (session !== shown) return;
    await complete(new URL(response.url).search, pending, () => session === shown);
  } catch (reason) { console.warn('Sign-in:', reason.name); if (session === shown) error = reason.text || t.e_failed; }
  if (shown && session === shown) drop(error || t.e_failed);
  if (quiet && !session) { error = ''; store(KNOWN, null); }
  busy = ''; render(); load();
}

// What the tab showed before it was loaded again. Without a token it can only be looked at.
function restore({ source, issuer, shown }) {
  if (issuer !== ISSUER || !shown || !(shown.until > Date.now())) return null;
  ({ apps = null, usage = null } = shown);
  return session = { ...shown, source, as: { issuer }, token: null };
}
function remember() {
  if (!session?.token) return;
  const { source, client, as, name, email, sub, provider, until } = session;
  const rows = value => Array.isArray(value) ? value : undefined;
  try {
    sessionStorage.setItem(SIGNED_IN, JSON.stringify({ source, issuer: as.issuer, client,
      ...(as.issuer === ISSUER && { shown: { name, email, sub, provider, until, apps: rows(apps), usage: rows(usage) } }) }));
  } catch { /* storage is full or blocked: the next load starts without it */ }
}

async function complete(answer, pending, wanted = () => true) {
  try { await finish(answer, pending, wanted); } catch (reason) {
    console.warn('Sign-in refused:', reason.code || reason.name);
    error = reason.text || (reason.error === 'access_denied' ? t.e_denied
      : ['login_required', 'interaction_required', 'consent_required'].includes(reason.error) ? t.e_expired : t.e_failed);
  }
}

async function finish(answer, pending, wanted) {
  const query = new URLSearchParams(answer);
  if (!pending || pending.state !== query.get('state') ||
      new URL(pending.redirect).searchParams.get('idp') !== query.get('idp')) throw Error('not asked for');
  const as = await discover(pending.issuer), client = { client_id: pending.client };
  const params = oauth.validateAuthResponse(as, client, query, pending.state);
  const response = await oauth.authorizationCodeGrantRequest(as, client, oauth.None(), params, pending.redirect, pending.verifier, options());
  let tokens;
  try {
    tokens = await oauth.processAuthorizationCodeResponse(as, client, response, { expectedNonce: pending.nonce, requireIdToken: true });
  } catch (reason) {
    if (reason.error === 'invalid_client') store(clientKey(as.issuer), null);
    throw reason;
  }
  await oauth.validateApplicationLevelSignature(as, response, options());
  const claims = oauth.getValidatedIdTokenClaims(tokens), ours = as.issuer === ISSUER;
  let name = claims.name || claims.preferred_username;
  if (!name && !ours && as.userinfo_endpoint) {
    try {
      const info = await oauth.processUserInfoResponse(as, client, claims.sub, await oauth.userInfoRequest(as, client, tokens.access_token, options()));
      name = info.name || info.preferred_username;
    } catch { /* the name is for display only */ }
  }
  if (!ours) store(clientKey(as.issuer), pending.client);
  if (!wanted()) return;
  // Only our own issuer may say that it passes on the subject of another provider.
  session = { as, source: pending.source, client: pending.client, token: tokens.access_token, hint: tokens.id_token, sub: claims.sub,
    name: typeof name === 'string' ? name : '', email: claims.email, provider: ours ? claims.idp_iss : as.issuer,
    until: Date.now() + (tokens.expires_in || 3600) * 1000 };
  remember();
  // A new tab may ask our own issuer, which still knows the person.
  if (ours) store(KNOWN, pending.source);
  const owner = session;
  setTimeout(() => { if (session === owner) drop(t.e_expired); }, owner.until - Date.now());
}

// A page shows an account only if it accepts the provider that confirmed it.
const accepts = (page, source) => !accepted[page] || accepted[page].includes(source) ||
  (accepted[page].includes(ANY) && !providers[source]?.domain);

function drop(message = '') {
  session = apps = usage = null; error = message;
  take(SIGNED_IN);
  render();
}

async function signOut() {
  const { hint, as } = session || {};
  drop();
  // The session at another provider belongs to that provider.
  if (as && as.issuer !== ISSUER) return;
  store(KNOWN, null);
  channel?.postMessage({ signedOut: true });
  let url;
  try {
    url = new URL((await discover(ISSUER)).end_session_endpoint);
    url.search = new URLSearchParams({ client_id: CLIENT, post_logout_redirect_uri: REDIRECT, ...(hint && { id_token_hint: hint }) });
    // The issuer asks for a confirmation, which the person has just given on this page.
    const asked = await fetch(url, { cache: 'no-store', ...options() });
    const form = new DOMParser().parseFromString(await asked.text(), 'text/html').getElementById('op.logoutForm');
    if (!form) { if (asked.ok) return; throw Error('no confirmation'); }
    const action = new URL(form.getAttribute('action'), ISSUER);
    if (action.origin !== ISSUER) throw Error('another origin');
    const body = new URLSearchParams(new FormData(form));
    body.set('logout', 'yes');
    if (!(await fetch(action, { method: 'POST', body, ...options() })).ok) throw Error('not signed out');
  } catch (reason) {
    console.warn('Sign-out:', reason.message);
    // Let the issuer show its own page rather than leave its session open unnoticed.
    if (url) location.assign(url);
  }
}

// --- lists ---
async function read(name) {
  const owner = session;
  const endpoint = owner.as['bifurcate_' + name + '_endpoint'];
  // Both lists are optional for a provider.
  if (!endpoint) return [];
  if (new URL(endpoint).protocol !== 'https:') throw Error(name + ' without HTTPS');
  const response = await fetch(endpoint, { headers: { Authorization: 'Bearer ' + owner.token },
    credentials: 'omit', cache: 'no-store', redirect: 'error', ...options() });
  if ([401, 403].includes(response.status)) { if (session === owner) drop(t.e_expired); return null; }
  if (!response.ok) throw Error(name + ' ' + response.status);
  const body = await response.json();
  const rows = body[name === 'usage' ? 'events' : name];
  if (!Array.isArray(rows)) throw Error(name);
  return session === owner ? rows.filter(row => row && typeof row === 'object') : null;
}

// Each list appears as soon as it is there. One that is shown already stays until the new one comes.
async function load(force) {
  const owner = session;
  if (!owner?.token || (owner.loaded && !force)) return;
  owner.loaded = true;
  if (!Array.isArray(apps)) apps = 'loading';
  if (!Array.isArray(usage)) usage = 'loading';
  render();
  const into = async (name, keep) => {
    const rows = await read(name).catch(() => 'failed');
    if (session !== owner) return;
    keep(rows); remember(); render();
  };
  await Promise.all([into('applications', rows => { apps = rows; }), into('usage', rows => { usage = rows; })]);
}

// Drawing a list again would lose its scroll position, so an unchanged one is left alone.
function list(target, rows, empty, draw) {
  const key = JSON.stringify([rows, target.id === 'usage-list' && apps]);
  if (target.drawn === key) return;
  target.drawn = key;
  if (Array.isArray(rows) && rows.length) { target.replaceChildren(draw(rows)); return; }
  const text = node('p', rows === 'failed' ? t.e_load : Array.isArray(rows) ? empty : t.loading);
  target.replaceChildren(text);
  if (rows === 'failed') {
    const again = node('button', t.retry);
    again.type = 'button';
    again.onclick = () => load(true);
    target.append(again);
  }
}

function applicationName(id) {
  return (Array.isArray(apps) && apps.find(app => app.id === id)?.name) || id;
}

// --- page ---
// An address that is not a page, such as #demo of the contact form, leaves the page as it is.
let latest = 'home';
function current() {
  const name = location.hash.slice(1) || 'home';
  return latest = pages.includes(name) ? name : aliases[name] || latest;
}

const nav = document.querySelector('re8ch-navigator');
const links = JSON.parse(nav.getAttribute('links'));

function render() {
  const page = current(), state = busy && !session ? 'busy' : session && accepts(page, session.source) ? 'in' : 'out';
  $('crumb').textContent = $('title').textContent = t[page];
  $('lead').textContent = t['d_' + page];
  document.title = (page === 'home' ? t.signin_title : t[page]) + ' · BiziOps';
  for (const el of all('[data-when]')) {
    const here = !el.dataset.pages || el.dataset.pages.split(' ').includes(page);
    el.hidden = el.dataset.when !== state || !here;
  }
  for (const el of all('[data-page]')) el.classList.toggle('is-current', el.dataset.page === page);
  $('error').hidden = !error; $('error').textContent = error;
  $('busy').hidden = state !== 'busy'; $('busy').textContent = busy;
  // The navigator reads the label only when its links change; the space makes them differ.
  // Drawing the navigator again drops the keyboard focus, so put it back.
  const focused = nav.shadowRoot?.activeElement?.getAttribute('href');
  nav.setAttribute('account-label', session ? session.name || t.account : busy ? t.account : t.signin);
  nav.setAttribute('links', JSON.stringify(links.map(link => ({ ...link, current: link.href === '#' + page }))) + (session ? ' ' : busy ? '  ' : ''));
  if (focused && !nav.shadowRoot.activeElement) [...nav.shadowRoot.querySelectorAll('a')].find(a => a.getAttribute('href') === focused && a.offsetParent)?.focus();
  $('ask').textContent = waiting ? t.busy : t.signin_text;
  if (state === 'out' && accepted[page]) sources(page);
  for (const button of all('#sources button')) button.ariaBusy = !!waiting && waiting.source === (button.dataset.source || ANY);
  if (!session) return;
  const name = session.name || session.email || t.account;
  $('who').textContent = $('hello-email').textContent = session.email || '';
  $('hello').textContent = t.hello.replace('{name}', () => name);
  $('avatar').textContent = [...name][0].toUpperCase();
  $('a-name').textContent = session.name || '–';
  $('a-email').textContent = session.email || '–';
  $('a-id').textContent = session.sub;
  // RE8CH signs people in at auth.re8ch.com; its tokens name the service behind that page.
  const provider = session.provider ? new URL(session.provider).host : '–';
  $('a-provider').textContent = provider === 'db-rw.re8ch.com' ? 'RE8CH · auth.re8ch.com' : provider;
  manage();
  $('a-until').textContent = when(session.until);
  $('apps-count').textContent = Array.isArray(apps) ? apps.length.toLocaleString(lang) : '';
  list($('apps-list'), apps, t.apps_empty, rows => scroll(node('ul', null, ...rows.map(app => {
    const item = node('li', null, node('div', null, node('strong', app.name || app.id), node('code', app.id)));
    try {
      const url = new URL(app.url);
      if (url.protocol === 'https:') {
        const a = node('a', url.host + ' ↗');
        a.href = url.href; a.rel = 'noopener noreferrer'; a.target = '_blank';
        item.append(a);
      }
    } catch { /* no address */ }
    return item;
  }))));
  list($('usage-list'), usage, t.usage_empty, rows => node('div', null,
    node('p', t.period + ': ' + utc(rows[0].periodStart) + ' – ' + utc(rows[0].periodEnd) + ' UTC'),
    scroll(table([t.resource, t.meter, t.quantity], rows.map(row => [applicationName(row.resourceRef), row.meter,
      Number(row.quantity).toLocaleString(lang, { maximumFractionDigits: 6 }) + ' ' + row.unit])))));
}

// Pages of the provider itself, such as RE8CH User Hub, where the person manages the account.
function manage() {
  let pages = providers[session.source]?.manage;
  if (!pages) try {
    const url = new URL(session.as.account_management_uri);
    pages = url.protocol === 'https:' ? { security: url.href } : {};
  } catch { pages = {}; }
  for (const el of all('[data-manage]')) el.replaceChildren(...Object.entries(pages).map(([label, href]) => {
    const a = node('a', t[label] + ' ↗');
    a.className = 'button secondary'; a.href = href; a.target = '_blank'; a.rel = 'noopener';
    return a;
  }));
}

function openOther(open) {
  $('other').hidden = !open;
  document.querySelector('[data-other]')?.setAttribute('aria-expanded', open);
}

// One button for each provider that the page accepts, around the mark of this site.
const globe = '<svg viewBox="0 0 24 24" aria-hidden="true"><circle cx="12" cy="12" r="10"/><path d="M2 12h20M12 2a15 15 0 0 1 0 20 15 15 0 0 1 0-20"/></svg>';
const hub = $('sources').firstElementChild;
let shown;
function sources(page) {
  if (shown === accepted[page].join()) return;
  shown = accepted[page].join();
  openOther(false);
  const buttons = accepted[page].map(source => {
    const button = node('button'), provider = providers[source];
    button.type = 'button'; button.className = 'hex';
    if (provider?.logo) {
      const logo = new Image(36, 36);
      logo.src = '/shell/' + provider.logo; logo.alt = '';
      button.append(logo);
    } else button.innerHTML = globe;
    button.append(node('strong', provider ? provider.name : t.other));
    if (provider) {
      button.dataset.source = source;
      button.onclick = () => signIn(() => named(source));
    } else {
      button.dataset.other = '';
      button.setAttribute('aria-controls', 'other');
      button.setAttribute('aria-expanded', 'false');
      button.onclick = () => { openOther($('other').hidden); if (!$('other').hidden) $('domain').focus(); };
    }
    return button;
  });
  const line = () => { const el = node('i'); el.ariaHidden = 'true'; return el; };
  $('sources').replaceChildren(buttons[0], line(), hub, ...buttons.slice(1).flatMap(button => [line(), button]));
}

async function receipts() {
  const response = await fetch('/customer-status/index.json', { cache: 'no-store', ...options() });
  if (!response.ok) return;
  const data = await response.json();
  const names = Object.fromEntries(data.customers.map(c => [c.id, c.name]));
  const rows = data.receipts.sort((a, b) => b.date.localeCompare(a.date)).map(r => {
    const link = node('a', r.date + ' ↗');
    link.href = r.run;
    return [names[r.customer] || r.customer, r.service, link, r.health];
  });
  if (!rows.length) return;
  $('receipts').querySelector('.table').replaceChildren(table([t.customer, t.service, t.date, t.health], rows));
  $('receipts').hidden = false;
}

const favicon = document.querySelector('link[rel=icon]');
function theme() {
  const mode = document.documentElement.dataset.theme === 'dark' ? 'dark' : 'light';
  favicon.href = '/shell/PRODUCTS/biziops/SVG/icon-' + mode + '.svg';
}

$('other').onsubmit = event => {
  event.preventDefault();
  signIn(() => typed($('domain').value.trim(), $('client').value.trim()));
};
// The client ID belongs to the address that was typed before it.
$('domain').oninput = () => {
  for (const el of all('[for=client], #client')) el.hidden = true;
  $('client').value = ''; $('client').required = false;
};
for (const el of all('[data-sign-out]')) el.onclick = signOut;
for (const el of all('[data-copy]')) el.onclick = async () => {
  try { await navigator.clipboard.writeText(el.parentElement.querySelector('code').textContent); } catch { return; }
  el.textContent = t.copied;
  setTimeout(() => { el.textContent = t.copy; }, 2000);
};
window.addEventListener('re8ch-theme-change', theme);

// --- clicks on the navigator ---
// It closes its menus only by their own button; a click elsewhere or on a link does it too.
function closeMenus(panel) {
  nav.closePopovers?.();
  if (!panel) return;
  nav.classList.remove('is-open');
  nav.shadowRoot?.querySelector('.re8ch-nav__panel')?.removeAttribute('data-open');
  nav.shadowRoot?.querySelector('.re8ch-nav__menu')?.setAttribute('aria-expanded', 'false');
}
// One click signs in with the first provider of the page; the others stay one click away on the page.
function start() {
  if (!accepted[current()]) { location.hash = '#account'; scrollTo(0, 0); }
  const source = accepted[current()].find(name => name !== ANY);
  if (source) signIn(() => named(source));
  else { render(); openOther(true); $('domain').focus(); }
}
nav.addEventListener('click', event => {
  const link = event.composedPath().find(el => el.tagName === 'A');
  if (!link || event.button || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
  closeMenus(true);
  if (link.dataset.authState && !session && !busy) { event.preventDefault(); start(); return; }
  // The mark leads to the address of this page; there is nothing to load again.
  if (link.origin === location.origin && link.pathname === location.pathname && !link.hash) { event.preventDefault(); location.hash = '#home'; }
});
document.addEventListener('pointerdown', event => {
  const path = event.composedPath();
  if (!path.some(el => el.dataset?.re8chMenu || el.dataset?.re8chMenuButton)) closeMenus(!path.includes(nav));
});
document.addEventListener('keydown', event => { if (event.key === 'Escape') closeMenus(true); });
// Another language shows the same page.
nav.addEventListener('re8ch-language-change', event => {
  const to = JSON.parse(nav.getAttribute('language-options')).find(option => option.value === event.detail.locale);
  if (to) location.assign(to.href + '#' + current());
});
window.addEventListener('hashchange', () => {
  const before = latest;
  if (current() === before) return;
  error = ''; render(); scrollTo(0, 0);
});
// The browser's Back button must not bring back a page that is waiting for the provider.
window.addEventListener('pageshow', event => { if (event.persisted) { busy = ''; render(); } });

theme();
const answer = take(ANSWER), remembered = take(SIGNED_IN), known = stored(KNOWN);
if (answer) {
  busy = t.busy; render();
  let pending;
  try { pending = JSON.parse(take(PENDING)); } catch { /* not ours */ }
  await complete(answer, pending);
  busy = '';
}
render();
let last;
try { last = JSON.parse(remembered); } catch { /* not ours */ }
// A provider that the page no longer accepts is not asked.
if (!answer && last?.source && (last.source === ANY || providers[last.source]) && accepts(current(), last.source)) resume(last);
else if (!session && !answer && providers[known]?.domain && accepts(current(), known)) resume(named(known), true);
// So that the sign-in window does not have to wait for it.
else if (!session) discover(ISSUER).catch(() => {});
load();
receipts().catch(() => {});

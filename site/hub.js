// The account hub of bzops.net. It is a public client of the issuer on the same origin.
// The token can only read and stays in memory. The tab remembers just that someone is signed in,
// so that a reload asks the issuer again without showing its pages.
import * as oauth from './vendor/oauth4webapi-3.8.9.js';

const CLIENT = 'bzops-web', ISSUER = new URL('https://bzops.net'), REDIRECT = 'https://bzops.net/';
const SIGNED_IN = 'bzops.signed-in', PENDING = 'bzops.pending', ANSWER = 'bzops.answer';
const t = JSON.parse(document.getElementById('texts').textContent);
const lang = document.documentElement.lang;
const $ = id => document.getElementById(id);
const all = selector => document.querySelectorAll(selector);
const pages = ['home', 'account', 'apps', 'usage', 'connect', 'apis', 'deploy'];
// Addresses of the former home page.
const aliases = { customers: 'deploy', modules: 'apis' };

const take = key => { try { const v = sessionStorage.getItem(key); sessionStorage.removeItem(key); return v; } catch { return null; } };
let session = null, busy = '', error = '', discovery, apps = null, usage = null;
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
// The discovery document may be cached for hours; always check that the copy is current.
const discover = () => discovery ??= oauth.discoveryRequest(ISSUER, { ...options(),
  [oauth.customFetch]: (url, init) => fetch(url, { ...init, cache: 'no-cache' }) })
  .then(response => oauth.processDiscoveryResponse(ISSUER, response))
  .catch(reason => { discovery = undefined; throw reason; });

async function signIn(domain, silent) {
  busy = t.busy; error = ''; render();
  try {
    const as = await discover();
    // An issuer that does not know this site yet: the same account opens there.
    if (as.biziops_hub_client !== CLIENT) { location.assign('https://bifurc.org/app/'); return; }
    const pending = { verifier: oauth.generateRandomCodeVerifier(), state: oauth.generateRandomState(),
      nonce: oauth.generateRandomNonce(), page: location.pathname + '#' + current() };
    sessionStorage.setItem(PENDING, JSON.stringify(pending));
    const url = new URL(as.authorization_endpoint);
    url.search = new URLSearchParams({ client_id: CLIENT, redirect_uri: REDIRECT, response_type: 'code',
      scope: 'openid profile email bifurcate.read', state: pending.state, nonce: pending.nonce,
      ...(silent ? { prompt: 'none' } : { bz_domain: domain }),
      code_challenge: await oauth.calculatePKCECodeChallenge(pending.verifier), code_challenge_method: 'S256' });
    if (silent) location.replace(url); else location.assign(url);
  } catch (reason) { console.warn('Sign-in:', reason.name); busy = ''; error = t.e_failed; render(); }
}

async function finish(answer) {
  const pending = JSON.parse(take(PENDING));
  const as = await discover(), client = { client_id: CLIENT };
  const params = oauth.validateAuthResponse(as, client, new URLSearchParams(answer), pending.state);
  const response = await oauth.authorizationCodeGrantRequest(as, client, oauth.None(), params, REDIRECT, pending.verifier, options());
  const tokens = await oauth.processAuthorizationCodeResponse(as, client, response, { expectedNonce: pending.nonce, requireIdToken: true });
  await oauth.validateApplicationLevelSignature(as, response, options());
  const { sub, name, email, idp_iss } = oauth.getValidatedIdTokenClaims(tokens);
  session = { token: tokens.access_token, hint: tokens.id_token, sub, name, email, provider: idp_iss,
    until: Date.now() + (tokens.expires_in || 3600) * 1000 };
  sessionStorage.setItem(SIGNED_IN, '1');
}

function drop(message = '') {
  session = apps = usage = null; error = message;
  take(SIGNED_IN);
  render();
}

async function signOut() {
  const hint = session?.hint;
  drop();
  try {
    const url = new URL((await discover()).end_session_endpoint);
    url.search = new URLSearchParams({ client_id: CLIENT, post_logout_redirect_uri: REDIRECT, ...(hint && { id_token_hint: hint }) });
    location.assign(url);
  } catch { /* this page is signed out; the issuer could not be reached */ }
}

// --- lists ---
async function read(name) {
  const owner = session;
  const as = await discover();
  const response = await fetch(as['bifurcate_' + name + '_endpoint'], { headers: { Authorization: 'Bearer ' + owner.token },
    credentials: 'omit', cache: 'no-store', redirect: 'error', ...options() });
  if ([401, 403].includes(response.status)) { if (session === owner) drop(t.e_expired); return null; }
  if (!response.ok) throw Error(name + ' ' + response.status);
  const body = await response.json();
  const rows = body[name === 'usage' ? 'events' : name];
  if (!Array.isArray(rows)) throw Error(name);
  return session === owner ? rows : null;
}

async function load(force) {
  if (!session || (apps && !force)) return;
  apps = usage = 'loading'; render();
  const [a, u] = await Promise.allSettled([read('applications'), read('usage')]);
  if (!session) return;
  apps = a.status === 'fulfilled' ? a.value : 'failed';
  usage = u.status === 'fulfilled' ? u.value : 'failed';
  render();
}

function list(target, rows, empty, draw) {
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
function current() {
  const name = location.hash.slice(1);
  return pages.includes(name) ? name : aliases[name] || 'home';
}

const nav = document.querySelector('re8ch-navigator');
const links = JSON.parse(nav.getAttribute('links'));

function render() {
  const page = current(), state = busy ? 'busy' : session ? 'in' : 'out';
  $('crumb').textContent = $('title').textContent = t[page];
  $('lead').textContent = t['d_' + page];
  document.title = (page === 'home' ? t.signin_title : t[page]) + ' · BiziOps';
  for (const el of all('[data-when]')) {
    const here = !el.dataset.pages || el.dataset.pages.split(' ').includes(page);
    el.hidden = el.dataset.when !== state || !here;
  }
  for (const el of all('[data-page]')) el.classList.toggle('is-current', el.dataset.page === page);
  $('error').hidden = !error; $('error').textContent = error;
  $('busy').hidden = !busy; $('busy').textContent = busy;
  // The navigator reads the label only when its links change; the space makes them differ.
  nav.setAttribute('account-label', session ? session.name || t.account : t.signin);
  nav.setAttribute('links', JSON.stringify(links.map(link => ({ ...link, current: link.href === '#' + page }))) + (session ? ' ' : ''));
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
  $('a-security').hidden = provider !== 'db-rw.re8ch.com';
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
  favicon.href = 'https://brand-assets.re8ch.com/PRODUCTS/biziops/SVG/icon-' + mode + '.svg';
}

document.querySelector('[data-domain]').onclick = event => signIn(event.currentTarget.dataset.domain);
document.querySelector('[data-other]').onclick = event => {
  const open = $('other').hidden;
  $('other').hidden = !open;
  event.currentTarget.setAttribute('aria-expanded', open);
  if (open) $('domain').focus();
};
$('other').onsubmit = event => { event.preventDefault(); signIn($('domain').value.trim().toLowerCase()); };
for (const el of all('[data-sign-out]')) el.onclick = signOut;
for (const el of all('[data-copy]')) el.onclick = async () => {
  try { await navigator.clipboard.writeText(el.parentElement.querySelector('code').textContent); } catch { return; }
  el.textContent = t.copied;
  setTimeout(() => { el.textContent = t.copy; }, 2000);
};
window.addEventListener('re8ch-theme-change', theme);
window.addEventListener('hashchange', () => { error = ''; render(); scrollTo(0, 0); });
// The browser's Back button must not bring back a page that is waiting for the provider.
window.addEventListener('pageshow', event => { if (event.persisted) { busy = ''; render(); } });

theme();
const answer = take(ANSWER), remembered = take(SIGNED_IN);
if (answer) {
  busy = t.busy; render();
  try { await finish(answer); } catch (reason) {
    console.warn('Sign-in refused:', reason.code || reason.name);
    error = reason.error === 'access_denied' ? t.e_denied
      : ['login_required', 'interaction_required', 'consent_required'].includes(reason.error) ? t.e_expired : t.e_failed;
  }
  busy = '';
}
render();
if (!answer && remembered) signIn(null, true);
if (session) setTimeout(() => drop(t.e_expired), session.until - Date.now());
load();
receipts().catch(() => {});

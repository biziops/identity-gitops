import test from 'node:test';
import assert from 'node:assert/strict';
import worker from './worker.mjs';

const env = { ORIGIN_HOST: 'origin.test' };

test('passes method, cookies and redirects through to the issuer', async (t) => {
  let seen;
  t.mock.method(globalThis, 'fetch', async (request, init) => {
    seen = { request, init };
    return new Response(null, { status: 303, headers: { location: 'https://bzops.net/auth/start' } });
  });
  const r = await worker.fetch(new Request('https://bzops.net/interaction/a?x=1', { headers: { cookie: 'a=b' } }), env);
  assert.equal(seen.request.url, 'https://origin.test/interaction/a?x=1');
  assert.equal(seen.request.headers.get('cookie'), 'a=b');
  assert.equal(seen.init.redirect, 'manual');
  assert.equal(r.status, 303);
  assert.equal(r.headers.get('location'), 'https://bzops.net/auth/start');
});

// A stand-in for the edge cache, and the time the Worker sees.
function edge(t, answers) {
  const kept = new Map(), calls = [], work = [];
  let now = 1e12;
  t.mock.method(Date, 'now', () => now);
  globalThis.caches = { default: {
    match: async (key) => kept.get(key)?.clone(),
    put: async (key, response) => { kept.set(key, response); },
  } };
  t.after(() => { delete globalThis.caches; });
  t.mock.method(globalThis, 'fetch', async (request) => { calls.push(request); return answers(request); });
  return {
    calls,
    pass: (seconds) => { now += seconds * 1000; },
    async get(path, init) {
      const r = await worker.fetch(new Request('https://bzops.net' + path, init), env, { waitUntil: (p) => work.push(p) });
      await Promise.all(work);
      return r;
    },
  };
}
const keys = () => Response.json({ keys: [] }, { headers: { 'cache-control': 'max-age=14400', 'set-cookie': 'a=b' } });

test('public documents come from the edge for five minutes', async (t) => {
  const e = edge(t, keys);
  for (const path of ['/oauth/jwks', '/.well-known/openid-configuration']) {
    const before = e.calls.length;
    const first = await e.get(path, { headers: { cookie: 'secret=1', authorization: 'Bearer x', origin: 'https://a.test' } });
    const sent = e.calls.at(-1);
    assert.equal(sent.url, 'https://origin.test' + path);
    assert.equal(sent.headers.get('cookie') ?? sent.headers.get('authorization') ?? sent.headers.get('origin'), null);
    const again = await e.get(path + '?x=1');
    for (const r of [first, again]) {
      assert.deepEqual(await r.json(), { keys: [] });
      assert.equal(r.headers.get('cache-control'), 'public, max-age=300');
      assert.equal(r.headers.get('access-control-allow-origin'), '*');
      assert.equal(r.headers.get('set-cookie') ?? r.headers.get('x-bzops-kept-at'), null);
    }
    assert.equal(e.calls.length, before + 1);
    e.pass(301);
    await e.get(path);
    assert.equal(e.calls.length, before + 2);
  }
});

test('a copy stands in while the issuer fails, and an error is never kept', async (t) => {
  let answers = keys;
  const e = edge(t, () => answers());
  await e.get('/oauth/jwks');
  e.pass(301);
  for (const failing of [() => new Response(null, { status: 503 }), () => { throw Error('down'); }]) {
    answers = failing;
    assert.equal((await e.get('/oauth/jwks')).status, 200);
    assert.equal((await e.get('/.well-known/openid-configuration')).status, 503);
  }
  answers = keys;
  assert.equal((await e.get('/.well-known/openid-configuration')).status, 200);
});

test('nothing that belongs to a person is kept', async (t) => {
  const e = edge(t, () => new Response('{}', { headers: { 'cache-control': 'no-store' } }));
  const requests = [['/oauth/authorize?a=1'], ['/oauth/token', { method: 'POST', body: 'a' }], ['/oauth/userinfo'],
    ['/interaction/a'], ['/auth/callback/re8ch?code=1'], ['/auth/session'], ['/session/end'],
    ['/oauth/bifurcate/usage'], ['/oauth/jwks', { method: 'OPTIONS' }], ['/oauth/jwks/']];
  for (const [path, init] of requests) {
    const before = e.calls.length;
    for (let i = 0; i < 2; i++) assert.equal((await e.get(path, init)).headers.get('cache-control'), 'no-store', path);
    assert.equal(e.calls.length, before + 2, path);
  }
});

test('an unreachable issuer is a 503, not an exception', async (t) => {
  const e = edge(t, () => { throw Error('down'); });
  for (const path of ['/oauth/jwks', '/oauth/authorize']) assert.equal((await e.get(path)).status, 503);
});

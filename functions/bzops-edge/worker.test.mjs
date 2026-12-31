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

test('an unreachable issuer is a 503, not an exception', async (t) => {
  t.mock.method(globalThis, 'fetch', async () => { throw Error('down'); });
  assert.equal((await worker.fetch(new Request('https://bzops.net/oauth/jwks'), env)).status, 503);
});

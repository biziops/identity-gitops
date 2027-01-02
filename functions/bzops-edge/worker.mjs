// bzops.net is a GitHub Pages site. Only the routes in wrangler.jsonc reach this
// Worker, which hands them to the issuer. The issuer answers as bzops.net.

// The same public documents for everyone. Everything else belongs to one person and is never kept.
const documents = new Set(['/.well-known/openid-configuration', '/oauth/jwks']);
const freshSeconds = 300;
// How long a copy may stand in for an issuer that does not answer.
const keptSeconds = 3600;
const keptAt = 'x-bzops-kept-at';

const fromIssuer = (request) => fetch(request, { redirect: 'manual', cf: { cacheTtl: 0 } });

function answer(copy) {
  const headers = new Headers(copy.headers);
  headers.delete(keptAt);
  headers.set('Cache-Control', `public, max-age=${freshSeconds}`);
  return new Response(copy.body, { status: 200, headers });
}

async function publicDocument(pathname, origin, ctx) {
  const key = 'https://bzops.net' + pathname;
  const cache = caches.default;
  const copy = await cache.match(key).catch(() => undefined);
  if (copy && Date.now() - Number(copy.headers.get(keptAt)) < freshSeconds * 1000) return answer(copy);
  let found;
  try {
    // Nothing of the caller goes along, so the copy cannot depend on who asked first.
    found = await fromIssuer(new Request(origin + pathname, { headers: { Accept: 'application/json' } }));
  } catch (error) {
    if (copy) return answer(copy);
    throw error;
  }
  if (found.status !== 200) return copy && found.status >= 500 ? answer(copy) : found;
  const headers = new Headers({
    'Content-Type': found.headers.get('Content-Type') ?? 'application/json',
    'Access-Control-Allow-Origin': '*',
    'Cache-Control': `public, max-age=${keptSeconds}`,
    [keptAt]: String(Date.now()),
  });
  const kept = new Response(found.body, { headers });
  ctx.waitUntil(cache.put(key, kept.clone()).catch(() => {}));
  return answer(kept);
}

export default {
  async fetch(request, env, ctx) {
    const url = new URL(request.url);
    url.protocol = 'https:';
    url.host = env.ORIGIN_HOST;
    try {
      if (request.method === 'GET' && documents.has(url.pathname)) return await publicDocument(url.pathname, url.origin, ctx);
      return await fromIssuer(new Request(url, request));
    } catch {
      return new Response(null, { status: 503, headers: { 'Cache-Control': 'no-store' } });
    }
  },
};

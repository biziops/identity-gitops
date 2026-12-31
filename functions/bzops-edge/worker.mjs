// bzops.net is a GitHub Pages site. Only the routes in wrangler.jsonc reach this
// Worker, which hands them to the issuer. The issuer answers as bzops.net.
export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    url.protocol = 'https:';
    url.host = env.ORIGIN_HOST;
    try {
      return await fetch(new Request(url, request), { redirect: 'manual', cf: { cacheTtl: 0 } });
    } catch {
      return new Response(null, { status: 503, headers: { 'Cache-Control': 'no-store' } });
    }
  },
};

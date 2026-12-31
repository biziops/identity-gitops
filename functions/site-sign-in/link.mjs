// Only the configured host can write links. Never accept subjects from a form.
export function registryFor(config, env) {
  if (env.LINK_HOST !== config.host) return null;
  const { re8ch, supabase, firebase } = config.sources;
  const providers = [re8ch,supabase,firebase].filter(Boolean);
  const url = new URL(env.LINK_RPC_URL);
  if (!re8ch || providers.length < 2 || new Set(providers.map(x=>x.issuer)).size !== providers.length ||
      !providers.every(s => s.issuer.startsWith('https://')) ||
      url.protocol !== 'https:' || !env.LINK_RPC_TOKEN) throw new Error('invalid registry config');
  return async (name, args) => {
    const response = await fetch(url.href.replace(/\/$/, '') + '/' + name, {
      method: 'POST', redirect: 'error', signal: AbortSignal.timeout(8000),
      headers: {
        Authorization: 'Bearer ' + env.LINK_RPC_TOKEN,
        ...(env.LINK_API_KEY && { apikey: env.LINK_API_KEY }),
        'Content-Type': 'application/json', 'Content-Profile': 'identity_registry',
      },
      body: JSON.stringify(args),
    });
    if (!response.ok) throw new Error('registry unavailable');
    const id = await response.json();
    if (id !== null && (typeof id !== 'string' || !/^[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}$/.test(id)))
      throw new Error('invalid registry response');
    return id;
  };
}

const escape = value => String(value).replaceAll('&','&amp;').replaceAll('<','&lt;').replaceAll('>','&gt;').replaceAll('"','&quot;');
export function linkPage(proof, message = '', status = 200, sources = {supabase:true}) {
  const account = ({issuer, subject, email}) =>
    `<p><strong>${escape(issuer)}</strong><br>${escape(email || '')}<br><code>${escape(subject)}</code></p>`;
  return new Response(`<!doctype html><html lang="zh-CN"><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1"><title>BiziOps · 关联账号</title>
<style>body{max-width:32rem;margin:10vh auto;padding:1.5rem;font:17px/1.6 system-ui;color:#162c39;overflow-wrap:anywhere}strong{color:#13675b}button{font:inherit;border:0;border-radius:.55rem;padding:.65rem 1rem;background:#13675b;color:white;margin:1rem .6rem 0 0;cursor:pointer}button:last-child:not(:first-child){background:#edf1f3;color:#162c39}p{padding:.8rem 0;border-top:1px solid #dde6ea}</style>
<main><strong>BiziOps / Identity</strong><h1>关联两个登录账号</h1>
${message ? '<p role="status">'+escape(message)+'</p>' : ''}
<form method="post" action="/auth/link">
${proof ? account(proof.first)+account(proof.second)+
`请核对两个账号。绑定后共用一个全局 ID，组织权限和余额保持独立。
<input type="hidden" name="ticket" value="${escape(proof.ticket)}">
<button name="action" value="confirm">确认绑定</button><button name="action" value="cancel">取消</button>`
: '先验证 RE8CH，再登录第二个账号，核对后确认绑定。<br>'+
 (sources.supabase ? '<button name="action" value="start">开始验证</button>' : '')+
 (sources.firebase ? '<button name="action" value="firebase">关联 Firebase</button>' : '')}
</form></main></html>`, {status, headers: {
    'Content-Type':'text/html; charset=utf-8','Cache-Control':'no-store','Referrer-Policy':'same-origin',
    'Content-Security-Policy':"default-src 'none'; style-src 'unsafe-inline'; frame-ancestors 'none'; base-uri 'none'",
  }});
}

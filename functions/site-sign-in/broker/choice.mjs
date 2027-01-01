// The same look as site/login/login.css and the account hub.
const style=`*{box-sizing:border-box}:root{color-scheme:light dark;--bg:light-dark(#fff,#000);--card:light-dark(#fff,#0b0b0c);--ink:light-dark(#171717,#ededed);--soft:light-dark(#666,#a3a3a3);--line:light-dark(#d4d4d4,#3f3f46);--accent:light-dark(#1558d6,#8bb4ff);--on:light-dark(#fff,#0b1220);--bad:light-dark(#b42318,#f97066)}
body{margin:0;min-height:100svh;display:grid;place-items:center;padding:18px;background:var(--bg);color:var(--ink);font:16px/1.5 system-ui,sans-serif}
main{width:min(100%,448px);background:var(--card);border:1px solid var(--line);border-radius:12px;padding:clamp(20px,5vw,36px);box-shadow:0 8px 24px #0f172a14}
header{display:flex;gap:10px;align-items:center;font-weight:600}header b{display:grid;place-items:center;width:34px;height:38px;background:var(--accent);color:var(--on);clip-path:polygon(50% 0,100% 25%,100% 75%,50% 100%,0 75%,0 25%)}small{font-size:14px;color:var(--soft);display:block;overflow-wrap:anywhere}
header small{margin-inline-start:auto;font-weight:400}h1{font-size:22px;line-height:1.3;margin:28px 0 18px}
label{display:flex;align-items:center;gap:10px;padding:15px 12px;border:1px solid var(--line);border-radius:8px;margin-top:10px;cursor:pointer}
label:has(:checked){border-color:var(--accent);background:color-mix(in srgb,var(--accent) 8%,transparent)}input{font:inherit;color:inherit;accent-color:var(--accent)}
input[type=radio]{height:18px;width:18px;flex:none}input[type=text]{width:100%;padding:12px;border:1px solid var(--line);border-radius:8px;margin-top:10px;background:var(--bg)}
form:not(:has([value=custom]:checked)) section{display:none}button{display:block;width:100%;font:inherit;font-weight:600;border:0;color:var(--on);background:var(--accent);padding:13px;border-radius:8px;margin-top:24px;cursor:pointer}button:hover{filter:brightness(1.1)}:focus-visible{outline:2px solid var(--accent);outline-offset:2px}[role=alert]{color:var(--bad);font-size:14px}`;

// The browser supplies a domain name only. Discovery stays bound to the registry.
// neutral: no provider is preselected or called preferred.
export function chooseUpstream(res, url, site, pinned, neutral=false) {
  const mode = url.searchParams.get('choice');
  if (!pinned && mode === 'auto') return {source:site.defaultSource, pinned:false};
  const domain = (pinned || url.searchParams.get('domain') || '').trim().toLowerCase();
  if ((pinned || mode === 'custom') && Object.hasOwn(site.domains, domain)) {
    const source = site.domains[domain];
    if (Object.hasOwn(site.clients, source)) return {source, pinned:true};
  }
  const invalid = Boolean(pinned || mode);
  const zh = /^zh/i.test(res.req?.headers['accept-language'] || '');
  const t = (en,cn) => zh ? cn : en;
  // form-action also covers every later redirect: back to the Pillars network, and from there to the
  // program on the same computer, the phone app, or a shared page.
  const pillars = 'https://*.pages.amocls.org:8449 http://127.0.0.1:* org.amocls.pillars:';
  res.writeHead(invalid ? 400 : 200, {
    'Content-Type':'text/html; charset=utf-8','Cache-Control':'no-store',
    'Referrer-Policy':'no-referrer','X-Content-Type-Options':'nosniff',
    'Content-Security-Policy':`default-src 'none'; style-src 'unsafe-inline'; form-action 'self' https://db-rw.re8ch.com https://auth.re8ch.com https://pilrs.org https://stsil.com https://bifurc.org https://srn.observer ${pillars}; base-uri 'none'; frame-ancestors 'none'`
  });
  res.end(`<!doctype html><html lang="${zh?'zh-CN':'en'}"><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1"><title>BiziOps · ${t('Sign in','登录')}</title>
<style>
${style}
</style><main><header><b>B</b>BiziOps<small>bzops.net</small></header>
<h1>${t('Choose an identity provider','选择身份提供方')}</h1>
<form method="get" autocomplete="off">
<label><input type="radio" name="choice" value="auto" required ${invalid||neutral?'':'checked'}><span><strong>RE8CH</strong>${neutral?'':' · '+t('Preferred','首选')}<small>auth.re8ch.com</small></span></label>
<label><input type="radio" name="choice" value="custom" ${invalid?'checked':''}><span>${t('Custom identity domain','自定义身份域名')}</span></label>
<section><input type="text" name="domain" aria-label="${t('Identity domain','身份域名')}" maxlength="253" autocapitalize="none" spellcheck="false" placeholder="auth.example.org"><small>${t('Use a domain registered with BiziOps.','请输入已在 BiziOps 登记的域名。')}</small></section>
${invalid?'<p role="alert">'+t('Unknown identity domain. Try again or select RE8CH.','未找到该身份域名，请重试或选择 RE8CH。')+'</p>':''}
<button>${t('Continue','继续')}</button></form></main></html>`);
  return null;
}

// Shown by /session/end. The library puts its form, with the token against forged requests, in `form`.
export function signOutPage(ctx, form) {
  const zh = /^zh/i.test(ctx.get('accept-language'));
  const t = (en,cn) => zh ? cn : en;
  ctx.body = `<!doctype html><html lang="${zh?'zh-CN':'en'}"><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1"><title>BiziOps · ${t('Sign out','退出登录')}</title>
<style>
${style}
</style><main><header><b>B</b>BiziOps<small>bzops.net</small></header>
<h1>${t('Sign out of BiziOps?','要退出 BiziOps 吗？')}</h1>
<small>${t('Products you are already signed in to stay signed in until their own session ends.','已经登录的产品会保持登录，直到各自的会话结束。')}</small>
${form}<button autofocus type="submit" form="op.logoutForm" name="logout" value="yes">${t('Sign out','退出登录')}</button></main></html>`;
}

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
*{box-sizing:border-box}body{margin:0;min-height:100svh;display:grid;place-items:center;padding:18px;background:#f0f4fa;color:#122340;font:16px/1.5 system-ui,sans-serif}
main{width:min(100%,448px);background:white;border:1px solid #dbe3ee;border-radius:20px;padding:clamp(20px,5vw,36px);box-shadow:0 12px 42px #1637710c}
header{display:flex;gap:10px;align-items:center;font-weight:750}header b{background:#1648ca;color:white;border-radius:9px;padding:4px 11px}small{font-size:14px;color:#51627d;display:block;overflow-wrap:anywhere}
header small{margin-left:auto;font-weight:400}h1{font-size:24px;line-height:1.3;margin:28px 0 18px}
label{display:flex;align-items:center;gap:10px;padding:15px 12px;border:1px solid #cfdaeb;border-radius:12px;margin-top:10px;cursor:pointer}
label:has(:checked){border-color:#285dd6;background:#f2f6ff}input{font:inherit;accent-color:#1648ca}
input[type=radio]{height:18px;width:18px;flex:none}input[type=text]{width:100%;padding:12px;border:1px solid #8ba3c7;border-radius:9px;margin-top:10px}
form:not(:has([value=custom]:checked)) section{display:none}button{display:block;width:100%;font:inherit;font-weight:650;border:0;color:white;background:#1648ca;padding:13px;border-radius:10px;margin-top:24px;cursor:pointer}button:hover{background:#113aa3}[role=alert]{color:#a31b2c;font-size:14px}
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

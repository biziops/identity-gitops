// Public routing only. Each product owns its PKCE state, callback and session.
// The CDN keeps this file for four hours: raise ?v= in index.html with every change here.
const params = new URLSearchParams(location.search);
const routes = new Map([
  ['pilrs-web', 'pilrs.org'],
  ['stsil-web', 'stsil.com'],
  ['siren-web', 'srn.observer'],
]);
const host = routes.get(params.get('client'));
const locale = params.get('lang') || 'en';
const lang = /^[a-z]{2,3}(-[a-zA-Z]{2,8}){0,2}$/.test(locale) ? locale : 'en';
const zh = lang.startsWith('zh');
const t = (en,cn) => zh ? cn : en;
const el = selector => document.querySelector(selector);
const form = el('form');
const error = el('[role=alert]');
const domain = form.elements.domain;
document.documentElement.lang = zh ? 'zh-CN' : 'en';
if (!host || window.top !== window.self) {
  el('#notice').textContent = t('Start sign-in from your product website.', '请从产品网站发起登录。');
} else {
  el('#heading').textContent = t('Choose an identity provider','选择身份提供方');
  el('#notice').textContent = t('You are signing in to ', '正在登录 ') + host;
  el('#preferred').textContent = t('Preferred','首选');
  el('#other').textContent = t('Custom identity domain','自定义身份域名');
  el('#hint').textContent = t('Use a domain registered with BiziOps.','请输入已在 BiziOps 登记的域名。');
  domain.setAttribute('aria-label', t('Identity domain','身份域名'));
  el('button').textContent = t('Continue','继续');
  // srn.observer favours no provider: the visitor has to pick one.
  if (host === 'srn.observer') {
    for (const option of form.elements.choice) option.checked = false;
    el('#preferred').parentElement.replaceChildren(el('#preferred').previousElementSibling, el('#preferred').nextElementSibling);
  }
  form.hidden = false;
  form.addEventListener('input', () => { error.hidden = true; });
  form.addEventListener('submit', event => {
    event.preventDefault();
    if (!form.elements.choice.value) {
      error.textContent = t('Choose an identity provider first.', '请先选择身份提供方。');
      error.hidden = false;
      return;
    }
    const selected = form.elements.choice.value === 'auto' ? 'auth.re8ch.com' : domain.value.trim().toLowerCase();
    const source = new Map([['auth.re8ch.com','re8ch'],['db-rw.re8ch.com','re8ch']]).get(selected);
    if (!source) {
      error.textContent = t('Domain not registered. Check the name or select RE8CH.', '域名尚未登记，请检查拼写或选择 RE8CH。');
      error.hidden = false;
      domain.focus();
      return;
    }
    const start = new URL('/auth/start', 'https://' + host);
    start.searchParams.set('source', source);
    // srn.observer keeps the requested view in its own cookie.
    const back = { 'pilrs.org': '/' + lang + '/account/', 'stsil.com': '/console/', 'srn.observer': '/' };
    start.searchParams.set('return_to', back[host]);
    location.assign(start);
  });
}

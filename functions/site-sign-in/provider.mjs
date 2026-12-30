import { routes } from './provider.gen.mjs';

export function selectProvider(primaryUp, outage, backupUp, denied) {
  return routes[Number(primaryUp) | Number(outage)<<1 | Number(backupUp)<<2 | Number(denied)<<3];
}

export const jwks = 'https://www.googleapis.com/service_accounts/v1/jwk/securetoken@system.gserviceaccount.com';
export const toolkit = 'https://identitytoolkit.googleapis.com/v1/';
export async function chooseLogin(config) {
  const issuer = config.sources.re8ch.issuer;
  let response;
  const probe = url => fetch(url, {redirect:'manual',cache:'no-store',signal:AbortSignal.timeout(3500)});
  try { response = await probe(issuer.replace(/\/$/,'') + '/.well-known/openid-configuration'); }
  catch { /* transport outage */ }
  const outage = !response || response.status >= 500;
  let primary = false, backup = false;
  if (response?.status === 200) {
    const doc = await response.json().catch(()=>null);
    primary = doc?.issuer === issuer && ['authorization_endpoint','token_endpoint','jwks_uri']
      .every(k => typeof doc[k] === 'string' && doc[k].startsWith('https://'));
  }
  if (outage) {
    try {
      const result = await probe(toolkit+'projects?key='+encodeURIComponent(config.firebaseKey));
      backup = result.ok && (await result.json()).projectId === config.firebaseNumber;
    } catch { /* unavailable */ }
  }
  return selectProvider(primary,outage,backup,!primary && !outage);
}

// Passwords go directly to Firebase. Never send refresh tokens to the Worker.
export function firebasePage(key, state, nonce, attempt) {
  const literal = s => JSON.stringify(s).replaceAll('<','\\u003c');
  return new Response(`<!doctype html><html lang="zh-CN"><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1"><title>BiziOps · Firebase</title>
<style>body{max-width:26rem;margin:12vh auto;padding:1.5rem;font:17px system-ui;color:#162c39}label,input,button{display:block;font:inherit}input,button{box-sizing:border-box;width:100%;padding:.75rem;margin:.5rem 0 1.25rem;border:1px solid #789;border-radius:.5rem}button{background:#13675b;color:white;cursor:pointer}</style>
<main><strong>BiziOps / Firebase</strong><h1>登录备用账号</h1>
<form method="post"><label>邮箱<input type="email" required autocomplete="username"></label>
<label>密码<input type="password" required autocomplete="current-password"></label>
<button>登录 Firebase</button></form><p role="status"></p></main>
<script nonce="${nonce}">
const form=document.querySelector('form'), button=document.querySelector('button');
form.onsubmit=async e=>{
 e.preventDefault();button.disabled=true;
 try{
  const res=await fetch('https://identitytoolkit.googleapis.com/v1/accounts:signInWithPassword?key='+encodeURIComponent(${literal(key)}),{
    method:'POST',redirect:'error',headers:{'Content-Type':'application/json'},
    body:JSON.stringify({email:form.elements[0].value,password:form.elements[1].value,returnSecureToken:true})});
  form.elements[1].value='';
  if(!res.ok)throw Error();
  const {idToken}=await res.json();
  const f=document.createElement('form');f.method='post';f.action='/auth/callback/firebase';
  for(const [name,value] of Object.entries({idToken,state:${literal(state)}})){
   const input=document.createElement('input');input.type='hidden';input.name=name;input.value=value;f.append(input);
  }
  document.body.append(f);f.submit();
 }catch{document.querySelector('[role=status]').textContent='登录失败，请检查账号或稍后重试。';button.disabled=false}
};
</script></html>`,{headers:{'Content-Type':'text/html; charset=utf-8','Cache-Control':'no-store',
    'Referrer-Policy':'same-origin','Set-Cookie':attempt,
    'Content-Security-Policy':"default-src 'none'; script-src 'nonce-"+nonce+"'; style-src 'unsafe-inline'; connect-src https://identitytoolkit.googleapis.com; form-action 'self'; frame-ancestors 'none'; base-uri 'none'"}});
}

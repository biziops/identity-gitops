import {Pool} from 'pg';
import {postgresAdapter} from './store.mjs';
import {issuer} from './issuer.mjs';
import {signIn} from '../worker.mjs';
import registry from '../sites.json' with {type:'json'};
import {cutover} from '../cutover.mjs';
import upstream from './upstreams.json' with {type:'json'};
import {createRequire} from 'node:module';
import {createServer,request} from 'node:https';
import {readFileSync} from 'node:fs';
import {X509Certificate,randomBytes,generateKeyPairSync,createHash} from 'node:crypto';
import assert from 'node:assert/strict';
import Provider from 'oidc-provider';
const {chromium}=createRequire(import.meta.url)('playwright-core');
// The live registry switches neither site, and pilrs.org left it: that site signs people
// in by itself. This drill runs both as if they had moved.
const live={...registry,sites:{...registry.sites,'pilrs.org':{defaultSource:'re8ch',clients:{re8ch:'pillars',biziops:'pilrs-web'}}}};
const sites=cutover(cutover(live,'pilrs.org'),'stsil.com','stsil-web');
const env={AUTH_COOKIE_KEY:randomBytes(32).toString('base64url')};
const {privateKey}=generateKeyPairSync('rsa',{modulusLength:2048});
const jwk={...privateKey.export({format:'jwk'}),kid:'local',use:'sig',alg:'RS256'};
upstream.sites['bzops.net'].clients.re8ch='local-upstream';
// EDGE=1 runs the issuer in the Workers runtime, as edge.mjs does, instead of Node with PostgreSQL.
const cookieKeys=[randomBytes(32).toString('hex')];
const edge=process.env.EDGE&&await (await import('./drill-runtime.mjs')).start({AUTH_COOKIE_KEY:env.AUTH_COOKIE_KEY,
 UPSTREAM_CLIENT_ID:'local-upstream',SIGNING_JWKS:JSON.stringify({keys:[jwk]}),COOKIE_KEYS:JSON.stringify(cookieKeys)},
 (url,options)=>globalThis.fetch(url,options));
const pool=edge?null:new Pool();
if(pool)await pool.query(readFileSync(new URL('store.sql',import.meta.url),'utf8'));
const forgetDelegations=()=>edge?edge.forget('DelegatedSession'):pool.query("delete from oidc_objects where kind='DelegatedSession'");
const app=edge?edge.handle:issuer({adapter:postgresAdapter(pool),sites:upstream,env,jwks:{keys:[jwk]},keys:cookieKeys,test:true});
const server=createServer({cert:readFileSync(process.env.TEST_CERT),key:readFileSync(process.env.TEST_KEY)},app);
await new Promise(r=>server.listen(0,'127.0.0.1',r));
function local(url,opts={}) {
 return new Promise((resolve,reject)=>{
 const u=new URL(url);
 const r=request({hostname:'127.0.0.1',port:server.address().port,path:u.pathname+u.search,method:opts.method||'GET',ca:readFileSync(process.env.TEST_CERT),servername:'localhost',headers:{...opts.headers,host:'bzops.net'}},res=>{
 const chunks=[];res.on('data',b=>chunks.push(b));res.on('end',()=>{
 const h=new Headers();for(let i=0;i<res.rawHeaders.length;i+=2)h.append(res.rawHeaders[i],res.rawHeaders[i+1]);
 resolve(new Response(Buffer.concat(chunks),{status:res.statusCode,headers:h}));
 })});r.on('error',reject);r.end(opts.body);
 });
}
const source=upstream.sources.re8ch.issuer;
let pending;
globalThis.fetch=async (url,options)=>{
 if(url instanceof Request && url.url==='https://stsil.com/api/space/probe'){
   const authorization=url.headers.get('authorization');
   assert.ok(authorization && authorization!=='Bearer upstream-only');
   return local('https://bzops.net/identity/rpc/my_tenant_runtime_contexts',{method:'POST',headers:{authorization},body:'{}'});
 }
 const u=new URL(url);
 if(u.host==='bzops.net')return local(url,options);
 if(u.host==='api.example')return new Response('ok');
 assert.equal(u.host,'db-rw.re8ch.com');
 if(url===upstream.ledger+'my_tenant_runtime_contexts'){
   assert.equal(options.headers.Authorization,'Bearer upstream-only');
   return Response.json([{role:'member',tenant_ref:'org-1',is_active:true}]);
 }
 if(url===upstream.ledger+'my_tenant_runtime_memberships'){
   assert.equal(options.headers.Authorization,'Bearer upstream-only');
   return Response.json([{tenant_ref:'org-1',role:'member'}]);
 }
 if(url===upstream.ledger+'my_oauth_applications'){
   assert.equal(options.headers.Authorization,'Bearer upstream-only');
   return Response.json([{application_id:'app-1',name:'Notes',client_uri:'https://notes.example',lifecycle:'active',redirect_uris:['https://notes.example/cb']},
     {application_id:'app-2',name:'Closed app',client_uri:null,lifecycle:'disabled'}]);
 }
 if(url===upstream.ledger+'bifurcate_resource_usage'){
   const {p_start,p_end}=JSON.parse(options.body);
   assert.equal(Date.parse(p_end)-Date.parse(p_start),86400000);
   return Response.json({items:[{tenant_ref:'org-1',resource_ref:'app-1',meter:'usage.requests',measurement_unit:'request',quantity:'12.5'},
     {tenant_ref:'org-2',resource_ref:'app-1',meter:'usage.requests',measurement_unit:'request',quantity:'900'}]});
 }
 if(url.endsWith('openid-configuration'))return Response.json({issuer:source,authorization_endpoint:source+'/authorize',token_endpoint:source+'/token',jwks_uri:source+'/keys'});
 if(url.endsWith('/keys'))return Response.json({keys:[jwk]});
 assert.ok(url.endsWith('/token'));
 const form=new URLSearchParams(options.body);
 assert.equal(form.get('redirect_uri'),'https://bzops.net/auth/callback/re8ch');
 assert.equal(createHash('sha256').update(form.get('code_verifier')).digest('base64url'),pending.get('code_challenge'));
 const {SignJWT}=await import('jose');
 const id_token=await new SignJWT({nonce:pending.get('nonce'),name:'Ada',email:'ada@example.org',email_verified:true}).setProtectedHeader({alg:'RS256',kid:'local'}).setIssuer(source).setAudience('local-upstream').setSubject('user-1').setExpirationTime('5m').sign(privateKey);
 return Response.json({id_token,access_token:'upstream-only',expires_in:3600});
};
const components=(process.env.RENDERED_SITES || '').split(':').filter(Boolean);
const products=new Map();
for(const file of components){
 const doc=JSON.parse(readFileSync(file,'utf8'));
 const [host]=Object.keys(doc.sites);
 const {closed:_,...moved}=sites.sites[host];
 assert.deepEqual(doc.sites[host],{...moved,clients:{biziops:moved.clients.biziops}});
 assert.deepEqual(doc.sources,{biziops:sites.sources.biziops});
 products.set(host,signIn(doc));
}
if(components.length)assert.equal(products.size,2);
const worker=signIn(sites);
// Providers of other people, which bzops.net signs in to from the browser. Neither knows RE8CH.
function outside(host,discovery,extra){
 const oidc=new Provider('https://'+host,{jwks:{keys:[{...jwk,kid:host}]},cookies:{keys:['test']},pkce:{required:()=>true},
  scopes:['openid','profile','bifurcate.read'],claims:{openid:['sub'],profile:['name']},discovery,
  interactions:{url:(_ctx,i)=>'/interaction/'+i.uid},
  findAccount:(_ctx,sub)=>({accountId:sub,claims:()=>({sub,name:'Grace',idp_iss:source})}),
  async loadExistingGrant(ctx){
   const grant=new oidc.Grant({accountId:ctx.oidc.session.accountId,clientId:ctx.oidc.client.clientId});
   grant.addOIDCScope('openid profile bifurcate.read');
   await grant.save();
   return grant;
  },...extra,features:{devInteractions:{enabled:false},...extra.features}});
 const handle=oidc.callback();
 return (req,res)=>{
  if(req.url.startsWith('/interaction/'))return oidc.interactionFinished(req,res,{login:{accountId:'user-1'}});
  if(req.url==='/reg'){
   // oidc-provider leaves CORS on its registration endpoint to the operator.
   res.setHeader('access-control-allow-origin','https://bzops.net');
   if(req.method==='OPTIONS'){res.writeHead(204,{'access-control-allow-headers':'content-type'}).end();return}
  }
  if(req.url!=='/applications')return handle(req,res);
  const headers={'access-control-allow-origin':'https://bzops.net','access-control-allow-headers':'authorization','content-type':'application/json'};
  if(req.method==='OPTIONS'){res.writeHead(204,headers).end();return}
  assert.match(req.headers.authorization,/^Bearer ./);
  res.writeHead(200,headers).end('{"applications":[{"id":"x-1","name":"Outside app","url":"javascript:alert(1)"}]}');
 };
}
const others={
 // Answers in the name of another provider.
 'nobody.test':(_req,res)=>res.writeHead(200,{'access-control-allow-origin':'*','content-type':'application/json'}).end('{"issuer":"https://register.test"}'),
 // Registers clients itself, and does not announce that its answers name it.
 'register.test':outside('register.test',{bifurcate_applications_endpoint:'https://register.test/applications',
  authorization_response_iss_parameter_supported:undefined},{features:{registration:{enabled:true}}}),
 // Only knows a client that its owner entered by hand.
 'manual.test':outside('manual.test',{},{clients:[{client_id:'by-hand',token_endpoint_auth_method:'none',redirect_uris:['https://bzops.net/']}]}),
};
const tls={cert:readFileSync(process.env.TEST_CERT),key:readFileSync(process.env.TEST_KEY)};
const pin=createHash('sha256').update(new X509Certificate(tls.cert).publicKey.export({type:'spki',format:'der'})).digest('base64');
// The published page accepts a federation everywhere. This makes its usage page name one source.
let oneSource=false;
const front=createServer(tls,async(req,res)=>{
 try {
  const u=new URL('https://'+req.headers.host+req.url),path=u.pathname;
  if(req.headers['sec-fetch-dest']==='document')console.log(u.host,path.replace(/\/[\w-]{20,}/g,'/…'));
  if(others[u.host])return await others[u.host](req,res);
  if(u.host==='bzops.net'){
   // As live: GitHub Pages serves everything that is not a route of functions/bzops-edge.
   if(!process.env.BZOPS_SITE||/^\/(\.well-known|oauth|interaction|login\/auth|identity|auth|session)\b/.test(path))return app(req,res);
   const file=path.endsWith('/')?path+'index.html':path;
   const type=file.endsWith('.js')?'text/javascript':file.endsWith('.css')?'text/css':file.endsWith('.json')?'application/json':file.endsWith('.svg')?'image/svg+xml':'text/html; charset=utf-8';
   let data;
   try{data=readFileSync(process.env.BZOPS_SITE+file)}catch{res.writeHead(404).end();return}
   if(oneSource&&file.endsWith('.html'))data=data.toString().replace(/("usage": )\[[^\]]*\]/,'$1["re8ch"]');
   res.writeHead(200,{'content-type':type}).end(data);return;
  }
  if(u.host==='db-rw.re8ch.com'){
   pending=u.searchParams;
   assert.equal(pending.get('redirect_uri'),'https://bzops.net/auth/callback/re8ch');
   res.writeHead(302,{location:pending.get('redirect_uri')+'?code=fixture&state='+pending.get('state')}).end();return;
  }
  if(u.host==='pillars-live.apps.re8ch.com'){res.writeHead(204,{'access-control-allow-origin':'https://pilrs.org'}).end();return}
  if(u.host==='stsil.com' && path==='/api/space/usage'){
    res.writeHead(403,{'content-type':'application/json'}).end('{"error":{"code":"no_organization"}}');return;
  }
  if(u.host==='brand-assets.re8ch.com'){
   const file=path.split('/').pop();
   const js=file.endsWith('.js');
   const headers={'access-control-allow-origin':'*','content-type':js?'application/javascript':'text/css'};
   if(process.env.BZ_SHELL && /^re8ch-[a-z-]+\.(css|js)$/.test(file)){
     res.writeHead(200,headers).end(readFileSync(process.env.BZ_SHELL+'/'+file));return;
   }
   res.writeHead(200,headers).end();return;
  }
  if(u.host==='bifurc.org' && process.env.BIFURC_DOCS){
   const file=path.endsWith('/')?path+'index.html':path;
   const type=file.endsWith('.js')?'text/javascript':file.endsWith('.css')?'text/css':'text/html; charset=utf-8';
   res.writeHead(200,{'content-type':type}).end(readFileSync(process.env.BIFURC_DOCS+file));return;
  }
  if(u.host==='srn.observer'){res.writeHead(200,{'content-type':'text/html'}).end('<title>Siren</title>');return}
  if(!['pilrs.org','stsil.com'].includes(u.host)){res.writeHead(204).end();return}
  if(path.startsWith('/auth/')||path==='/api/space/probe'){
   const r=await (products.get(u.host)??worker).fetch(new Request(u.href,{headers:req.headers,method:req.method}),env);
   res.writeHead(r.status,{...Object.fromEntries(r.headers),'set-cookie':r.headers.getSetCookie()}).end(await r.text());return;
  }
  const root=process.env[u.host==='pilrs.org'?'PILLARS_DIST':'STRATA_DIST'];
  if(root&&!path.includes('..')){
   try{
    const data=readFileSync(root+path+(path.endsWith('/')?'index.html':''));
    res.writeHead(200,{'content-type':path.endsWith('.js')?'text/javascript':path.endsWith('.css')?'text/css':'text/html; charset=utf-8'}).end(data);return
   }catch{}
  }
  res.writeHead(200,{'content-type':'text/html'}).end('<title>Home</title>');
 }catch(e){console.log(e.name);res.writeHead(500).end()}
});
await new Promise(r=>front.listen(0,'127.0.0.1',r));
const browser=await chromium.launch({...(process.env.CHROME_PATH?{executablePath:process.env.CHROME_PATH}:{channel:'chrome'}),args:['--no-proxy-server','--host-resolver-rules=MAP * 127.0.0.1:'+front.address().port,'--ignore-certificate-errors-spki-list='+pin]});
try{
 const page=await (await browser.newContext()).newPage();
 const errors=[];page.on('pageerror',e=>errors.push(e.message));
 page.on('console',m=>{if(m.type()==='error'&&!m.text().startsWith('Failed to load resource'))errors.push(m.text().slice(0,200))});
 page.on('console',m=>{if(m.type()==='warning')console.log(m.text().slice(0,200))});
 page.on('response',r=>{if(r.status()>=400)console.log(r.status(),new URL(r.url()).pathname.slice(0,28))});
 page.setDefaultTimeout(9000);
 for(const [host,back] of [['pilrs.org','/en/account/'],['stsil.com','/console/']]){
  await page.context().clearCookies();
  await page.setViewportSize(host==='pilrs.org'?{width:1360,height:860}:{width:390,height:844});
  const base='https://'+host;
  const home=base+back;
  if(host==='pilrs.org' && process.env.BZ_SHELL && process.env.PILLARS_DIST){
   await page.goto(base+'/en/');
   await page.locator('re8ch-navigator a[data-auth-state=signed-out][href*="/account/"]:visible').first().click();
   await page.waitForURL(home);
  }else await page.goto(home);
  if(host==='pilrs.org'&&process.env.PILLARS_DIST){
   const radio=page.locator('input[name=idp][value=biziops]');
   await radio.waitFor();
   assert.ok(await radio.isChecked());
   assert.equal(await page.locator('input[name=idp]').count(),1);
   assert.doesNotMatch(await page.locator('[data-auth-choices]').innerText(),/re8ch/i);
   assert.equal(new URL(await page.locator('[data-auth-login]').evaluate(a=>a.href)).searchParams.get('source'),'biziops');
   if(process.env.BZ_SCREEN)await page.screenshot({path:process.env.BZ_SCREEN+'/pilrs.png',fullPage:true});
   await page.locator('[data-auth-login]').click();
  }
  else if(process.env.STRATA_DIST) {
   await page.goto(home+'#/organization');
   await page.getByRole('button',{name:/sign in|登录/i}).first().click();
  } else await page.goto(base+'/auth/start?return_to='+back);
  await page.waitForURL('https://bzops.net/interaction/*');
  const preferred=page.locator('input[value=auto]');
  const custom=page.locator('input[value=custom]');
  const domain=page.locator('input[name=domain]');
  assert.ok(await preferred.isChecked());
  assert.ok(!await domain.isVisible());
  if(process.env.BZ_SCREEN)await page.screenshot({path:process.env.BZ_SCREEN+'/'+host+'.png'});
  await custom.check();
  await domain.fill('untrusted.test');
  await domain.clear();
  await preferred.check();
  assert.ok(!await domain.isVisible());
  if(host==='stsil.com'){
   await custom.check();
   if(process.env.BZ_SCREEN)await page.screenshot({path:process.env.BZ_SCREEN+'/custom.png'});
   await domain.fill('untrusted.test');
   await page.locator('button').click();
   await page.locator('[role=alert]').waitFor();
   assert.equal(new URL(page.url()).hostname,'bzops.net');
   await domain.fill('AUTH.RE8CH.COM');
  }
  await page.locator('button').click();
  await page.waitForURL(home+'*');
  await page.locator('input[name=idp]:visible').waitFor({state:'hidden'});
  const session=()=>page.evaluate(async()=> (await fetch('/auth/session')).json());
  const s=await session();
  assert.equal(s.user?.source,'biziops');
  assert.deepEqual(s.user.key,{source:'re8ch',subject:'user-1'});
  assert.deepEqual([s.user.name,s.user.email],['Ada','ada@example.org']);
  if(host==='stsil.com'){
    const response=await page.evaluate(async()=>{const r=await fetch('/api/space/probe');return [r.status,await r.text()]});
    assert.deepEqual(response,[200,'[{"role":"member","tenant_ref":"org-1","is_active":true}]']);
    console.log('PASS Strata scoped ledger call');
  }
  assert.equal(await page.evaluate(async()=> (await fetch('/auth/logout',{method:'POST'})).status),204);
  assert.equal((await session()).user,null);
  console.log('PASS',host,'login, subject, logout');
 }
 if(process.env.BIFURC_DOCS){
  // The published static page: no Worker, so discovery, keys and tokens cross origins in the browser.
  await page.context().clearCookies();
  await page.goto('https://bifurc.org/app/');
  await page.locator('[name=issuer]').fill('bzops.net');
  await page.locator('summary').click();
  await page.locator('[name=client]').fill('bifurc-web');
  await page.locator('form .primary').click();
  await page.waitForURL('https://bzops.net/interaction/*');
  await page.locator('button').click();
  await page.waitForURL('https://bifurc.org/app/');
  await page.locator('[data-subject]').filter({hasText:'user-1'}).waitFor();
  assert.equal(await page.locator('[data-issuer]').textContent(),'https://bzops.net');
  assert.equal(await page.locator('[data-name]').textContent(),'Ada');
  await page.getByText('Notes',{exact:true}).waitFor();
  assert.match(await page.locator('main').innerText(),/12\.5/);
  assert.doesNotMatch(await page.locator('main').innerText(),/Closed app|900|912/);
  console.log('PASS bifurc.org login, applications, usage');
  // The saved authorization ended while the sign-in lives on: ask RE8CH again instead of showing nothing.
  await forgetDelegations();
  await page.context().clearCookies({name:'__Host-access'});
  await page.goto('https://bifurc.org/app/');
  const sent=page.waitForRequest(r=>r.url().endsWith('/oauth/bifurcate/applications') && r.method()==='GET');
  await page.locator('[data-presets] button').click();
  const headers={authorization:(await sent).headers().authorization};
  await page.getByText('Notes',{exact:true}).waitFor();
  const path='https://bzops.net/oauth/bifurcate/applications';
  assert.equal((await local(path,{headers:{...headers,origin:'https://bifurc.org'}})).headers.get('access-control-allow-origin'),'https://bifurc.org');
  assert.equal((await local(path,{headers:{...headers,origin:'https://evil.test'}})).headers.get('access-control-allow-origin'),null);
  assert.equal((await local(path)).status,403);
  assert.equal((await local(path,{method:'POST',headers})).status,405);
  assert.equal((await local('https://bzops.net/identity/rpc/billing_wallets',{method:'POST',headers,body:'{}'})).status,403);
  await forgetDelegations();
  assert.equal((await local(path,{headers})).status,403);
  console.log('PASS bifurc.org read limits and renewal');
 }
 if(process.env.BZOPS_SITE){
  // Two sign-ins at once: the first waits at the choice while the second one finishes.
  const pair=await browser.newContext(),[slow,fast]=[await pair.newPage(),await pair.newPage()];
  const ask=(client,back,more='')=>'https://bzops.net/oauth/authorize?response_type=code&client_id='+client+'&redirect_uri='+encodeURIComponent(back)
   +'&scope=openid&state=s&nonce=n&code_challenge='+'a'.repeat(43)+'&code_challenge_method=S256'+more;
  await slow.goto(ask('siren-web','https://srn.observer/auth/callback/biziops'));
  await fast.goto(ask('bzops-web','https://bzops.net/','&bz_domain=auth.re8ch.com'));
  await fast.waitForURL(u=>u.host==='bzops.net'&&u.pathname==='/');
  await slow.locator('input[value=auto]').check();
  await slow.locator('button').click();
  await slow.waitForURL(u=>u.host==='srn.observer'&&u.searchParams.has('code'));
  await pair.close();
  console.log('PASS two sign-ins at once');
  // The account hub signs in on its own issuer and comes back to the language it started in.
  const shot=async name=>{if(process.env.BZ_SCREEN){await page.waitForTimeout(700);await page.screenshot({path:process.env.BZ_SCREEN+'/hub-'+name+'.png',fullPage:true})}};
  await page.context().clearCookies();
  await page.goto('https://bzops.net/zh-CN/#usage');
  let steps=[];
  const count=q=>{const u=new URL(q.url());if(q.isNavigationRequest()&&u.host==='bzops.net'&&u.pathname.length>1&&!u.pathname.startsWith('/zh-CN/'))steps.push(u.pathname)};
  page.on('request',count);
  await page.locator('[data-source=re8ch]').click();
  await page.waitForURL('https://bzops.net/zh-CN/#usage');
  // Every redirect costs a distant person half a second: one step out to RE8CH and one back.
  assert.deepEqual(steps,['/oauth/authorize','/auth/callback/re8ch']);
  page.off('request',count);
  assert.ok(!(await page.context().cookies('https://bzops.net')).some(c=>c.name==='__Host-flow'));
  await page.locator('#usage-list td').filter({hasText:'12.5'}).waitFor();
  assert.match(await page.locator('#usage-list').innerText(),/Notes/);
  assert.doesNotMatch(await page.locator('main').innerText(),/900|912/);
  await shot('usage');
  await page.goto('https://bzops.net/zh-CN/#apps');
  await page.getByText('notes.example').waitFor();
  assert.doesNotMatch(await page.locator('#apps-list').innerText(),/Closed app/);
  await shot('apps');
  await page.goto('https://bzops.net/zh-CN/#account');
  // No token is written to the browser's storage.
  assert.equal(await page.evaluate(()=>JSON.stringify({...sessionStorage,...localStorage}).includes('eyJ')),false);
  const {shown:_shown,...kept}=JSON.parse(await page.evaluate(()=>sessionStorage.getItem('bzops.signed-in')));
  assert.deepEqual(kept,{source:'re8ch',issuer:'https://bzops.net',client:'bzops-web'});
  assert.equal(await page.locator('#a-id').textContent(),'user-1');
  await page.waitForFunction(()=>document.querySelector('re8ch-navigator').shadowRoot?.textContent.includes('Ada'));
  assert.equal(await page.locator('#a-email').textContent(),'ada@example.org');
  await shot('account');
  await page.goto('https://bzops.net/zh-CN/');
  await shot('home');
  // A reload signs in again through the issuer's own session, without a page in between.
  const renewed=['applications','usage'].map(list=>page.waitForResponse(r=>r.url().endsWith('/oauth/bifurcate/'+list)));
  await page.reload();
  await page.locator('#hello').filter({hasText:'Ada'}).waitFor();
  await Promise.all(renewed);
  // A token that stopped working ends the sign-in instead of showing empty lists.
  await forgetDelegations();
  await page.goto('https://bzops.net/de/#apps');
  await page.locator('#error:visible').waitFor();
  await page.locator('#sign-in').waitFor();
  await page.locator('[data-source=re8ch]').click();
  await page.waitForURL('https://bzops.net/de/#apps');
  await page.getByText('notes.example').waitFor();
  // Signing out ends the session at the issuer as well, and the page stays where it is.
  const signOut=async()=>{
   const ended=page.waitForResponse(r=>r.url().startsWith('https://bzops.net/session/end/')&&r.request().method()==='POST');
   await page.locator('.tools [data-sign-out]').click();
   await page.locator('.tools [data-sign-out]').waitFor({state:'hidden'});
   await (await ended).finished();
   await page.waitForTimeout(300);
   assert.ok(!(await page.context().cookies('https://bzops.net')).some(c=>c.name==='_session'));
  };
  await signOut();
  assert.equal(page.url(),'https://bzops.net/de/#apps');
  await page.reload();
  await page.locator('#sign-in').waitFor();
  assert.equal(await page.evaluate(()=>sessionStorage.getItem('bzops.signed-in')),null);
  // An answer nobody asked for is refused, and leaves the address at once.
  await page.goto('https://bzops.net/?code=x&state=y');
  await page.locator('#error:visible').waitFor();
  assert.equal(page.url(),'https://bzops.net/');
  // The page itself needs nothing from the RE8CH CDN.
  const cdn=[];page.on('request',q=>{if(new URL(q.url()).host==='brand-assets.re8ch.com')cdn.push(q.url())});
  await page.goto('https://bzops.net/fr/');
  await page.waitForFunction(()=>document.querySelector('re8ch-navigator').shadowRoot?.querySelector('a')&&document.querySelector('re8ch-footer').textContent+document.querySelector('re8ch-footer').shadowRoot?.textContent);
  await shot('shell');
  // A provider of somebody else: no account of ours, no token of ours, its own applications.
  const other=async address=>{
   if(!await page.locator('#other').isVisible())await page.locator('[data-other]').click();
   await page.locator('#domain').fill(address);
   await page.locator('#other button').click();
  };
  await other('nobody.test');
  await page.locator('#error:visible').waitFor();
  assert.equal(new URL(page.url()).pathname,'/fr/');
  assert.ok(await page.locator('#other').isVisible());
  await other('register.test');
  await page.locator('#hello').filter({hasText:'Grace'}).waitFor();
  assert.equal(page.url(),'https://bzops.net/fr/#home');
  await page.goto('https://bzops.net/fr/#account');
  // It claims to pass on a RE8CH account, and is not believed.
  assert.equal(await page.locator('#a-provider').textContent(),'register.test');
  assert.equal(await page.locator('[data-manage] a').count(),0);
  await shot('outside');
  await page.goto('https://bzops.net/fr/#apps');
  await page.getByText('Outside app').waitFor();
  assert.equal(await page.locator('#apps-list a').count(),0);
  await page.reload();
  await page.getByText('Outside app').waitFor();
  await page.locator('.tools [data-sign-out]').click();
  await page.locator('#sign-in').waitFor();
  // A provider that needs a client ID says so and shows the address to register.
  await other('https://manual.test/');
  await page.locator('#client').waitFor();
  assert.match(await page.locator('#error').textContent(),/https:\/\/bzops\.net\//);
  await shot('client');
  await page.locator('#client').fill('by-hand');
  await page.locator('#other button').click();
  await page.locator('#apps-list p').waitFor();
  await page.goto('https://bzops.net/fr/#home');
  await page.locator('#hello').filter({hasText:'Grace'}).waitFor();
  // A page that names one source offers only that one, and does not accept another sign-in.
  oneSource=true;
  await page.reload();
  await page.locator('#hello').filter({hasText:'Grace'}).waitFor();
  await page.goto('https://bzops.net/fr/#usage');
  await page.locator('#sign-in').waitFor();
  assert.equal(await page.locator('#sources button').count(),1);
  assert.ok(!await page.locator('#usage-list').isVisible());
  await shot('single');
  await page.locator('[data-source=re8ch]').click();
  await page.waitForURL('https://bzops.net/fr/#usage');
  await page.locator('#usage-list td').filter({hasText:'12,5'}).waitFor();
  oneSource=false;
  // Typing the address of a source that the page lists is the same as its button.
  await page.goto('https://bzops.net/fr/#home');
  await signOut();
  await other('AUTH.RE8CH.COM');
  await page.locator('#hello').filter({hasText:'Ada'}).waitFor();
  // On a phone the menu of the header opens again after it changed the page.
  const menu=page.locator('re8ch-navigator .re8ch-nav__menu'),tab=name=>page.locator(`re8ch-navigator .re8ch-nav__tabs a[href="#${name}"]`);
  for(const name of ['deploy','apis']){await menu.click();await tab(name).click();await page.locator(`[data-page=${name}]`).waitFor();assert.ok(!await tab(name).isVisible())}
  await signOut();
  // With a mouse the page never leaves: one click on the header, a small window, and the account is there.
  await page.setViewportSize({width:1360,height:860});
  await page.goto('https://bzops.net/zh-CN/#connect');
  await page.evaluate(()=>{window.stayed=true});
  const account=page.locator('re8ch-navigator .re8ch-nav__actions [data-auth-state]');
  const [popup]=await Promise.all([page.waitForEvent('popup'),account.click()]);
  await popup.waitForEvent('close');
  await page.locator('#a-name').filter({hasText:'Ada'}).waitFor();
  assert.equal(page.url(),'https://bzops.net/zh-CN/#account');
  assert.equal(await page.locator('[data-page=account] [data-manage] a').count(),3);
  await shot('desktop-account');
  await tab('home').click();
  await page.locator('#hello').filter({hasText:'Ada'}).waitFor();
  await shot('desktop-home');
  for(const name of ['apps','usage','connect','apis','deploy']){await tab(name).click();await page.locator(`[data-page=${name}]`).waitFor()}
  await page.locator('re8ch-navigator .re8ch-nav__brand').click();
  await page.locator('#hello').waitFor();
  // A menu closes with a click beside it, and an address that is not a page changes nothing.
  const languages=page.locator('re8ch-navigator .re8ch-nav__actions [data-re8ch-menu=language]');
  await page.locator('re8ch-navigator .re8ch-nav__actions [data-re8ch-menu-button=language]').click();
  await languages.locator('button').first().waitFor();
  await page.locator('#title').click();
  await languages.locator('button').first().waitFor({state:'hidden'});
  await tab('usage').click();
  await page.locator('#usage-list').waitFor();
  await page.evaluate(()=>{location.hash='#demo'});
  await page.waitForTimeout(200);
  assert.ok(await page.locator('#usage-list').isVisible());
  assert.equal(await page.evaluate(()=>window.stayed),true);
  // Another language keeps the page and the account, without a trip to the provider.
  const visited=[];page.on('request',q=>{if(q.isNavigationRequest())visited.push(new URL(q.url()).pathname)});
  await page.locator('re8ch-navigator .re8ch-nav__actions [data-re8ch-menu-button=language]').click();
  await languages.locator('[data-language-option=de]').click();
  await page.waitForURL('https://bzops.net/de/#usage');
  await page.locator('#usage-list td').filter({hasText:'12,5'}).waitFor();
  assert.deepEqual(visited.filter(path=>path!=='/de/'),[]);
  // A reload shows the same page before the provider has answered, and signing out then is final.
  let answerNow;const held=new Promise(r=>{answerNow=r});
  await page.route('**/oauth/authorize?*',async route=>{await held;await route.continue()});
  await page.reload();
  await page.locator('#usage-list td').filter({hasText:'12,5'}).waitFor();
  assert.ok(await page.locator('.tools [data-sign-out]').isVisible());
  await signOut();
  answerNow();
  await page.waitForTimeout(700);
  assert.ok(await page.locator('#sign-in').isVisible());
  await page.unroute('**/oauth/authorize?*');
  const [back]=await Promise.all([page.waitForEvent('popup'),page.locator('[data-source=re8ch]').click()]);
  await back.waitForEvent('close');
  await page.locator('#usage-list td').filter({hasText:'12,5'}).waitFor();
  // So does a new tab. Signing out in one tab signs the other out.
  const second=await page.context().newPage();
  await second.goto('https://bzops.net/fr/');
  await second.locator('#hello').filter({hasText:'Ada'}).waitFor();
  await signOut();
  await second.locator('#sign-in').waitFor();
  await second.close();
  // Closing the window cancels. The next click opens it again.
  await page.context().route('**/oauth/authorize?*',route=>route.fulfill({body:'waiting'}));
  const [closed]=await Promise.all([page.waitForEvent('popup'),page.locator('[data-source=re8ch]').click()]);
  await closed.waitForURL('**/oauth/authorize?*');
  await page.locator('#sources [aria-busy=true]').waitFor();
  await shot('waiting');
  await closed.close();
  await page.locator('#sources [data-source=re8ch][aria-busy=false]').waitFor();
  await page.context().unroute('**/oauth/authorize?*');
  const [again]=await Promise.all([page.waitForEvent('popup'),page.locator('[data-source=re8ch]').click()]);
  await again.waitForEvent('close');
  await page.locator('#usage-list td').filter({hasText:'12,5'}).waitFor();
  // Another provider uses the same window.
  await signOut();
  const [outsideWindow]=await Promise.all([page.waitForEvent('popup'),other('register.test')]);
  await outsideWindow.waitForEvent('close');
  await page.locator('.tools [data-sign-out]').waitFor();
  assert.equal(page.url(),'https://bzops.net/de/#usage');
  await page.locator('.tools [data-sign-out]').click();
  await page.locator('#sign-in').waitFor();
  assert.deepEqual(cdn,[]);
  console.log('PASS bzops.net hub login, lists, language, expiry, sign-out, clicks, window');
 }
 {
  // srn.observer: no provider is preselected, and its token reads the person's organizations only.
  await page.context().clearCookies();
  const verifier=randomBytes(32).toString('base64url'),redirect_uri='https://srn.observer/auth/callback/biziops';
  const authorize='https://bzops.net/oauth/authorize?'+new URLSearchParams({client_id:'siren-web',response_type:'code',
   scope:'openid profile email',state:'s',redirect_uri,code_challenge_method:'S256',
   code_challenge:createHash('sha256').update(verifier).digest('base64url')});
  const signInToken=async()=>{
   await page.waitForURL(redirect_uri+'?*');
   const r=await local('https://bzops.net/oauth/token',{method:'POST',headers:{'content-type':'application/x-www-form-urlencoded'},
    body:new URLSearchParams({client_id:'siren-web',grant_type:'authorization_code',code:new URL(page.url()).searchParams.get('code'),code_verifier:verifier,redirect_uri}).toString()});
   assert.equal(r.status,200);
   return {authorization:'Bearer '+(await r.json()).access_token};
  };
  await page.goto(authorize);
  await page.waitForURL('https://bzops.net/interaction/*');
  assert.equal(await page.locator('input:checked').count(),0);
  assert.doesNotMatch(await page.locator('form').innerText(),/Preferred/);
  await page.locator('button').click();
  assert.equal(new URL(page.url()).hostname,'bzops.net');
  await page.locator('input[value=auto]').check();
  await page.locator('button').click();
  const headers=await signInToken();
  const me=await (await local('https://bzops.net/oauth/userinfo',{headers})).json();
  assert.deepEqual([me.sub,me.idp_iss,me.name,me.email,me.email_verified],['user-1',source,'Ada','ada@example.org',true]);
  const rpc=(name,h=headers)=>local('https://bzops.net/identity/rpc/'+name,{method:'POST',headers:h,body:'{}'});
  assert.deepEqual(await (await rpc('my_tenant_runtime_memberships')).json(),[{tenant_ref:'org-1',role:'member'}]);
  for(const name of ['my_tenant_runtime_contexts','billing_wallets','my_oauth_applications'])assert.equal((await rpc(name)).status,403);
  assert.equal((await rpc('my_tenant_runtime_memberships',{authorization:'Bearer none'})).status,403);
  assert.equal((await local('https://bzops.net/oauth/bifurcate/usage',{headers})).status,403);
  // The RE8CH authorization ended while the sign-in lives on: the next sign-in renews it.
  await forgetDelegations();
  await page.context().clearCookies({name:'__Host-access'});
  assert.equal((await rpc('my_tenant_runtime_memberships')).status,403);
  await page.goto(authorize);
  assert.equal((await rpc('my_tenant_runtime_memberships',await signInToken())).status,200);
  console.log('PASS srn.observer login, organizations, limits and renewal');
 }
 for(const [client_id,origin,allowed] of [['bifurc-web','https://bifurc.org','https://bifurc.org'],['bifurc-web','https://evil.test',null],['pilrs-web','https://bifurc.org',null]]){
  const r=await local('https://bzops.net/oauth/token',{method:'POST',headers:{origin,'content-type':'application/x-www-form-urlencoded'},
   body:new URLSearchParams({client_id,grant_type:'authorization_code',code:'none',code_verifier:'x'.repeat(43),redirect_uri:'https://bifurc.org/app/'}).toString()});
  assert.equal(r.status,400);
  assert.equal(r.headers.get('access-control-allow-origin'),allowed);
 }
 const other=await local('https://bzops.net/oauth/authorize?'+new URLSearchParams({client_id:'bifurc-web',response_type:'code',scope:'openid',redirect_uri:'https://bifurc.org/',code_challenge:'x'.repeat(43),code_challenge_method:'S256'}));
 assert.equal(other.status,400);
 const bad=await local('https://bzops.net/login/untrusted.test');
 assert.equal(bad.status,400);
 const explicit=await local('https://bzops.net/login/auth.re8ch.com?client_id=pilrs-web');
 assert.equal(explicit.status,302);
 assert.equal(new URL(explicit.headers.get('location'),'https://bzops.net').searchParams.get('bz_domain'),'auth.re8ch.com');
 assert.deepEqual(errors,[]);
}finally{await browser.close();server.close();front.close();await (edge??pool).end()}

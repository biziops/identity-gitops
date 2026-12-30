// Run via link.chrome.sh. Uses a disposable PostgreSQL database and local OIDC fixtures.
import { X509Certificate, createHash } from 'node:crypto';
import { createRequire } from 'node:module';
import assert from 'node:assert/strict';
import { createServer } from 'node:https';
import { readFileSync } from 'node:fs';
import { signIn } from './worker.mjs';
const require = createRequire(import.meta.url);
const { chromium } = require('playwright-core');
const { Client } = require('pg');
const db = new Client();
await db.connect();
await db.query('set role biziops_linker');
const sources = {re8ch:{issuer:'https://one.test'},supabase:{issuer:'https://two.test'}};
const clients = {re8ch:'client1',supabase:'client2'};
const pair = await crypto.subtle.generateKey({name:'ECDSA',namedCurve:'P-256'},true,['sign','verify']);
const key = {...await crypto.subtle.exportKey('jwk',pair.publicKey),kid:'test'};
const b64 = value => Buffer.from(JSON.stringify(value)).toString('base64url');
const codes = new Map();
const live=process.env.BIZIOPS_FIREBASE_DRILL==='1';
const realFetch=globalThis.fetch;
let primaryStatus=200;
if(live){
  sources.firebase={issuer:'https://securetoken.google.com/biziops-identity-trial'};
  clients.firebase='biziops-identity-trial';
}
let second = 'UUID-002', offline = false, writes = 0;
const failures = [];
globalThis.fetch = async (address, options) => {
  const {origin,pathname} = new URL(address);
  if(live && ['https://identitytoolkit.googleapis.com','https://www.googleapis.com'].includes(origin))
    return realFetch(address,options);
  if(origin===sources.re8ch.issuer && pathname==='/.well-known/openid-configuration' && primaryStatus!==200)
    return new Response(null,{status:primaryStatus});
  if (origin === 'https://registry.test') {
    assert.equal(options.headers['Content-Profile'],'identity_registry');
    assert.equal(options.headers.Authorization,'Bearer test-only');
    if (offline) return new Response(null,{status:503});
    const a = JSON.parse(options.body);
    const write = pathname === '/rpc/link_identity';
    if (write) writes++;
    else assert.equal(pathname,'/rpc/resolve_identity');
    const result = write
      ? await db.query('select identity_registry.link_identity($1,$2,$3,$4) id',[a.first_issuer,a.first_subject,a.second_issuer,a.second_subject])
      : await db.query('select identity_registry.resolve_identity($1,$2) id',[a.provider,a.account]);
    return Response.json(result.rows[0].id);
  }
  if (pathname === '/.well-known/openid-configuration') return Response.json({
    issuer:origin,authorization_endpoint:base.replace('127.0.0.1','localhost')+'/authorize',token_endpoint:origin+'/token',jwks_uri:origin+'/keys'});
  if (pathname === '/keys') return Response.json({keys:[key]});
  assert.equal(pathname,'/token');
  const fields = new URLSearchParams(options.body);
  const code = fields.get('code');
  const q = codes.get(code);
  codes.delete(code);
  assert.equal(fields.get('redirect_uri'),q.get('redirect_uri'));
  assert.equal(fields.get('client_id'),q.get('client_id'));
  assert.equal(Buffer.from(await crypto.subtle.digest('SHA-256',new TextEncoder().encode(fields.get('code_verifier')))).toString('base64url'),q.get('code_challenge'));
  const claims = {iss:origin,aud:q.get('client_id'),nonce:q.get('nonce'),exp:Date.now()/1000+120,
    sub:origin===sources.re8ch.issuer?'UUID-001':second,email:'same@example.org',email_verified:true};
  const data = b64({kid:'test',alg:'ES256'})+'.'+b64(claims);
  const sig = await crypto.subtle.sign({name:'ECDSA',hash:'SHA-256'},pair.privateKey,new TextEncoder().encode(data));
  return Response.json({id_token:data+'.'+Buffer.from(sig).toString('base64url')});
};
const server = createServer({key:readFileSync(process.env.TEST_KEY),cert:readFileSync(process.env.TEST_CERT)},async(req,res)=>{
  try {
    if(req.url.startsWith('/authorize?')){
      const q=new URL(req.url,base).searchParams;
      const code=crypto.randomUUID();
      codes.set(code,q);
      const location=q.get('redirect_uri')+'?'+new URLSearchParams({code,state:q.get('state')});
      res.writeHead(302,{location});res.end();return;
    }
    if(req.url==='/home'||req.url==='/favicon.ico'){res.writeHead(200,{'content-type':'text/html'});res.end('<title>Home</title>');return;}
    const chunks=[];
    for await (const chunk of req) chunks.push(chunk);
    const response=await worker.fetch(new Request(base+req.url,{method:req.method,headers:req.headers,
      ...(chunks.length?{body:Buffer.concat(chunks)}:{})}),env);
    res.writeHead(response.status,{...Object.fromEntries(response.headers),'set-cookie':response.headers.getSetCookie()});
    res.end(await response.text());
  } catch(e) {failures.push(String(e));res.writeHead(500);res.end();}
});
await new Promise(resolve=>server.listen(0,'127.0.0.1',resolve));
const host='127.0.0.1:'+server.address().port, base='https://'+host;
const env={LINK_HOST:host,LINK_RPC_URL:'https://registry.test/rpc',LINK_RPC_TOKEN:'test-only',AUTH_COOKIE_KEY:Buffer.from(crypto.getRandomValues(new Uint8Array(32))).toString('base64url')};
if(live){
  env.FIREBASE_WEB_API_KEY=process.env.FIREBASE_WEB_API_KEY;
  env.FIREBASE_PROJECT_NUMBER='1049269715918';
}
const worker=signIn({sources,sites:{[host]:{defaultSource:'re8ch',clients}}});
const pin=createHash('sha256').update(new X509Certificate(readFileSync(process.env.TEST_CERT)).publicKey.export({type:'spki',format:'der'})).digest('base64');
const browser=await chromium.launch({channel:'chrome',args:['--ignore-certificate-errors-spki-list='+pin]});
try {
  const page=await browser.newPage();
  page.on('pageerror',e=>failures.push(e.message));
  page.on('console',e=>{if(e.type()==='error'&&!/status of (409|503|403)/.test(e.text())) failures.push(e.text());});
  page.setDefaultTimeout(live ? 25000 : 6000);
  const click=name=>page.getByRole('button',{name}).click();
  const status=()=>page.getByRole('status').innerText();
  const session=async source=>{
    await page.goto(base+'/auth/start?source='+source+'&return_to=/home');
    return page.evaluate(async()=> (await fetch('/auth/session')).json());
  };
  await page.goto(base+'/auth/link');
  await click('开始验证');
  assert.deepEqual(await page.locator('code').allTextContents(),['UUID-001','UUID-002']);
  const stale=await page.locator('[name=ticket]').inputValue();
  await click('取消');
  assert.match(await status(),/已取消/);
  assert.equal((await session('re8ch')).user.globalId,null);
  await page.goto(base+'/auth/link');
  await click('开始验证');
  const post=(ticket,origin=base)=>page.context().request.post(base+'/auth/link',{ignoreHTTPSErrors:true,headers:{Origin:origin},form:{action:'confirm',ticket}});
  assert.equal((await post(stale)).status(),403);
  const ticket=await page.locator('[name=ticket]').inputValue();
  assert.equal((await post(ticket,'https://else.test')).status(),403);
  assert.equal(writes,0);
  await click('确认绑定');
  const success=await status();
  assert.match(success,/绑定成功/);
  assert.equal((await post(ticket)).status(),403);
  const id=(await session('re8ch')).user.globalId;
  assert.ok(id && success.includes(id));
  assert.equal((await session('supabase')).user.globalId,id);
  await page.goto(base+'/auth/link');
  await click('开始验证');
  await click('确认绑定');
  assert.equal(await status(),success);
  second='UUID-003';
  await click('开始验证');
  await click('确认绑定');
  assert.match(await status(),/已有其他绑定/);
  assert.equal((await session('supabase')).user.globalId,null);
  offline=true;
  assert.equal((await page.goto(base+'/auth/session')).status(),503);
  offline=false;
  assert.equal((await session('re8ch')).user.globalId,id);
  if(live){
    await page.context().clearCookies();
    await (await import('./firebase.chrome.mjs')).firebaseDrill({page,base,key:env.FIREBASE_WEB_API_KEY,
      request:realFetch,primary:s=>primaryStatus=s,registry:b=>offline=b,globalId:id,
      assertClean:()=>assert.equal(failures.length,0)});
  }
  assert.deepEqual(failures,[]);
  console.log(browser.version(),'PASS cancel, stale form, origin, explicit link, replay, both logins, retry, conflict, outage recovery');
} finally {await browser.close();server.close();await db.end();}

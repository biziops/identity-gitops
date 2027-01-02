// The issuer of server.mjs at the Cloudflare edge. One Durable Object runs the same code and keeps
// the sign-in state beside it, so that no step of a sign-in crosses the network to read it.
import {DurableObject} from 'cloudflare:workers';
import {handleAsNodeRequest} from 'cloudflare:node';
import {createServer} from 'node:http';
import {issuer} from './issuer.mjs';
import {sqliteAdapter} from './store-edge.mjs';
import registry from './upstreams.json' with {type:'json'};

const origin='https://bzops.net',host='bzops.net',port=8080,sweepEvery=3600_000;

function configured(env){
  for(const name of ['UPSTREAM_CLIENT_ID','AUTH_COOKIE_KEY','SIGNING_JWKS','COOKIE_KEYS'])if(!env[name])throw Error('Missing '+name);
  const sites=structuredClone(registry);
  sites.sites[host].clients.re8ch=env.UPSTREAM_CLIENT_ID;
  return {sites,jwks:JSON.parse(env.SIGNING_JWKS),keys:JSON.parse(env.COOKIE_KEYS)};
}

export class Issuer extends DurableObject {
  constructor(ctx,env){
    super(ctx,env);
    const store=sqliteAdapter(ctx.storage);
    this.sweep=store.sweep;
    createServer(issuer({...configured(env),env,adapter:store.Adapter,proxy:true})).listen(port);
    ctx.blockConcurrencyWhile(async()=>{if(await ctx.storage.getAlarm()===null)await ctx.storage.setAlarm(Date.now()+sweepEvery)});
  }
  async alarm(){
    this.sweep();
    await this.ctx.storage.setAlarm(Date.now()+sweepEvery);
  }
  fetch(request){return handleAsNodeRequest(port,request)}
}

export default {
  async fetch(request,env){
    const url=new URL(request.url);
    if(url.host!==host)return new Response(null,{status:404});
    const headers=new Headers(request.headers);
    // Only this Worker says how the person arrived. The issuer believes these names.
    for(const name of [...headers.keys()])if(/^(x-forwarded-|forwarded$)/.test(name))headers.delete(name);
    headers.set('x-forwarded-proto','https');
    headers.set('host',host);
    const body=['GET','HEAD'].includes(request.method)?undefined:await request.arrayBuffer();
    const stub=env.ISSUER.get(env.ISSUER.idFromName(origin),{locationHint:env.ISSUER_LOCATION});
    try{return await stub.fetch(url,{method:request.method,headers,body,redirect:'manual'})}
    catch{return new Response(null,{status:503,headers:{'Cache-Control':'no-store'}})}
  },
};

import {chooseUpstream} from './choice.mjs';
// BiziOps terminates the downstream OIDC flow. Upstream credentials never
// become product credentials. Keep the provider and login Worker same-origin.
import Provider from 'oidc-provider';
import clients from './clients.json' with {type:'json'};
import { signIn, delegatedAccess } from '../worker.mjs';

// As long as a grant, so that every token issued for a sign-in finds it.
const profileSeconds=12*3600;
// A static page finishes the sign-in in the browser. Other sites use the login Worker's callback.
const callbacks={'bifurc.org':'/app/'};

export function issuer({origin='https://bzops.net', sites, env, jwks, keys, adapter, primarySubject, test=false}) {
  const host=new URL(origin).host;
  if (origin!=='https://bzops.net' && !test) throw Error('unexpected issuer');
  if (!test && (!adapter || !jwks?.keys?.length || !keys?.length)) throw Error('persistent provider configuration required');
  // Linking another login must not rename an existing product account.
  async function subject(user){
    if(user.source==='re8ch')return user.subject;
    if(!user.globalId || !primarySubject)throw Error('unlinked provider');
    const sub=await primarySubject(user.globalId,sites.sources.re8ch.issuer);
    if(!sub)throw Error('missing primary binding');
    return sub;
  }
  const upstream=signIn(sites);
  const profiles=new adapter('Profile');
  const oidc=new Provider(origin,{
    extraParams:['bz_domain'],
    ...(adapter && {adapter}),jwks,cookies:{keys},responseTypes:['code'],
    features:{devInteractions:{enabled:false}},
    pkce:{required:()=>true},
    routes:{authorization:'/oauth/authorize',token:'/oauth/token',jwks:'/oauth/jwks'},
    clients:Object.entries(clients).map(([site,client_id])=>({
      client_id,token_endpoint_auth_method:'none',grant_types:['authorization_code'],
      response_types:['code'],redirect_uris:['https://'+site+(callbacks[site]??'/auth/callback/biziops')]
    })),
    interactions:{url:(_ctx,interaction)=>'/interaction/'+interaction.uid},
    // Every subject is a RE8CH subject, see subject(). Say so, so that a product keeps its keys.
    // The name and email are for display, and only as RE8CH last gave them.
    claims:{openid:['sub','idp_iss'],profile:['name'],email:['email','email_verified']},conformIdTokenClaims:false,
    async findAccount(_ctx,sub){return {accountId:sub,claims:async()=>({...await profiles.find(sub),sub,idp_iss:sites.sources.re8ch.issuer})}},
    // Our own sites need no consent page. Strata still takes that step, because it stores a storage authorization there.
    async loadExistingGrant(ctx){
      const {client,session,result}=ctx.oidc;
      const grantId=result?.consent?.grantId || session.grantIdFor(client.clientId);
      const found=grantId && await oidc.Grant.find(grantId);
      if(found || client.clientId!==clients['pilrs.org'])return found || undefined;
      const grant=new oidc.Grant({accountId:session.accountId,clientId:client.clientId});
      grant.addOIDCScope('openid profile email');
      await grant.save();
      return grant;
    },
    // Ask RE8CH again after an hour: an account closed there must not keep signing in here.
    ttl:{Session:3600,Interaction:600,Grant:12*3600,AccessToken:3600,IdToken:600,AuthorizationCode:60},
  });
  const delegated=new adapter('DelegatedSession');
  const handle=oidc.callback();
  return async (req,res)=>{
    try {
      if (req.headers.host!==host) {res.writeHead(400).end();return}
      const url=new URL(req.url,origin);
      if(url.origin!==origin){res.writeHead(400).end();return}
      if(url.pathname.startsWith('/identity/rpc/')){
        const rpc=url.pathname.slice('/identity/rpc/'.length);
        const allowed=['bifurcate_model_read','credits_spend_report','bifurcate_resource_quotas',
          'organization_directory','bifurcate_resource_tree','my_tenant_runtime_contexts','billing_wallets'];
        const bearer=/^Bearer ([^ ]+)$/i.exec(req.headers.authorization||'');
        if(req.method!=='POST'||!allowed.includes(rpc)||!bearer){res.writeHead(403).end();return}
        const token=await oidc.AccessToken.find(bearer[1]);
        const saved=token?.grantId && await delegated.find(token.grantId);
        if(!saved || token.clientId!==clients['stsil.com'] || saved.sub!==token.accountId){
          res.writeHead(403).end();return;
        }
        const access=await delegatedAccess(sites,env,host,{cookie:saved.cookie});
        if(!access){res.writeHead(401).end();return}
        const chunks=[];let size=0;
        for await(const b of req){size+=b.length;if(size>32768){res.writeHead(413).end();return}chunks.push(b)}
        const result=await fetch(sites.ledger+rpc,{method:'POST',redirect:'error',
          headers:{'Content-Type':'application/json',Authorization:'Bearer '+access.token},
          body:Buffer.concat(chunks),signal:AbortSignal.timeout(8000)});
        res.writeHead(result.status,{'Content-Type':'application/json','Cache-Control':'no-store'})
          .end(Buffer.from(await result.arrayBuffer()));return;
      }
      const match=/^\/interaction\/([\w-]+)(\/finish)?$/.exec(url.pathname);
      const route=/^\/login\/([a-z0-9.-]+)$/.exec(url.pathname);
      if(route){
        if(!Object.hasOwn(sites.sites[host].domains,route[1])){res.writeHead(400).end();return}
        url.searchParams.set('bz_domain',route[1]);
        url.searchParams.set('prompt','login');
        res.writeHead(302,{location:'/oauth/authorize?'+url.searchParams}).end();return;
      }
      if (!match && !url.pathname.startsWith('/auth/')) return handle(req,res);
      const send=async r=>{
        res.writeHead(r.status,{...Object.fromEntries(r.headers),'set-cookie':r.headers.getSetCookie()});
        res.end(await r.text());
      };
      const call=async (target,method='GET',body)=>upstream.fetch(new Request(target,{headers:req.headers,method,body}),env);
      if (!match) {
        const chunks=[];let size=0;
        for await(const b of req){size+=b.length;if(size>32768){res.writeHead(413).end();return}chunks.push(b)}
        return await send(await call(url,req.method,size?Buffer.concat(chunks):undefined));
      }
      const info=await oidc.interactionDetails(req,res);
      if(info.uid!==match[1] || req.method!=='GET') throw Error('interaction mismatch');
      const {prompt,params,session}=info;
      if(prompt.name==='login'){
        const back='/interaction/'+info.uid+'/finish';
        if(!match[2]){
          const choice=chooseUpstream(res,url,sites.sites[host],params.bz_domain);
          if(!choice)return;
          const q=new URLSearchParams({source:choice.source,return_to:back});
          if(choice.pinned)q.set('pinned','1');
          return await send(await call(origin+'/auth/start?'+q));
        }
        const r=await call(origin+'/auth/session');
        if (!r.ok) throw Error('upstream unavailable');
        const {user}=await r.json();
        if (!user || user.interaction!==info.uid || url.searchParams.has('login')) throw Error('missing login');
        const accountId=await subject(user);
        if (!user.globalId && user.source!=='re8ch') throw Error('unlinked provider');
        // Another login that is linked to this account does not rename it.
        if (user.source==='re8ch') await profiles.upsert(accountId,{
          ...(user.name && {name:user.name}),...(user.email && {email:user.email,email_verified:true})},profileSeconds);
        return await oidc.interactionFinished(req,res,{login:{accountId}},{mergeWithLastSubmission:false});
      }
      if(prompt.name!=='consent'|| !Object.values(clients).includes(params.client_id)) throw Error('unknown client');
      const grant=info.grantId ? await oidc.Grant.find(info.grantId) :
        new oidc.Grant({accountId:session.accountId,clientId:params.client_id});
      grant.addOIDCScope('openid profile email');
      const grantId=await grant.save();
      if(params.client_id===clients['stsil.com']){
        const r=await call(origin+'/auth/session');
        const user=r.ok && (await r.json()).user;
        const access=await delegatedAccess(sites,env,host,req.headers);
        if(!access || !user || (await subject(user))!==session.accountId)
          throw Error('no matching storage authorization');
        const cookie=req.headers.cookie.split(/; */).filter(x=>/^__Host-(session|access)=/.test(x)).join('; ');
        await delegated.upsert(grantId,{cookie,sub:session.accountId,grantId},access.exp-Math.floor(Date.now()/1000));
      }
      return await oidc.interactionFinished(req,res,{consent:{grantId}},{mergeWithLastSubmission:true});
    }catch{if(!res.headersSent)res.writeHead(503,{'Cache-Control':'no-store'});res.end()}
  };
}

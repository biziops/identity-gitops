import {chooseUpstream,signOutPage} from './choice.mjs';
// BiziOps terminates the downstream OIDC flow. Upstream credentials never
// become product credentials. Keep the provider and login Worker same-origin.
import Provider from 'oidc-provider';
import clients from './clients.json' with {type:'json'};
import { signIn, delegatedAccess } from '../worker.mjs';
import {follow} from './follow.mjs';
import {applications,usage,readScope,readPaths} from './reads.mjs';

// As long as a grant, so that every token issued for a sign-in finds it.
const profileSeconds=12*3600;
// A static page finishes the sign-in in the browser. Other sites use the login Worker's callback.
// The public Pillars network is a relay that finishes the sign-in itself.
const callbacks={'bzops.net':'/','bifurc.org':'/app/','login.pages.amocls.org:8449':'/.pillars/callback'};

// Ledger functions that a product's service may call for the signed-in person, by client.
const ledgerCalls={
  [clients['stsil.com']]:['bifurcate_model_read','credits_spend_report','bifurcate_resource_quotas',
    'organization_directory','bifurcate_resource_tree','my_tenant_runtime_contexts','billing_wallets'],
  // The Siren data service decides what to show from the person's organizations.
  [clients['srn.observer']]:['my_tenant_runtime_memberships'],
};
// These products read for the person after sign-in, so the sign-in keeps a RE8CH authorization for them.
const readers=[clients['bzops.net'],clients['bifurc.org'],clients['srn.observer']];
// These show the person their own applications and usage. bzops.net reads from its own origin.
const hubs=[clients['bzops.net'],clients['bifurc.org']];

export function issuer({origin='https://bzops.net', sites, env, jwks, keys, adapter, primarySubject, proxy=false, test=false}) {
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
  const delegated=new adapter('DelegatedSession');
  const oidc=new Provider(origin,{
    extraParams:['bz_domain'],
    scopes:['openid','offline_access',readScope],
    discovery:{biziops_hub_client:clients['bzops.net'],bifurcate_applications_endpoint:origin+readPaths.applications,bifurcate_usage_endpoint:origin+readPaths.usage},
    ...(adapter && {adapter}),jwks,cookies:{keys},responseTypes:['code'],
    features:{devInteractions:{enabled:false},rpInitiatedLogout:{enabled:true,logoutSource:signOutPage}},
    pkce:{required:()=>true},
    routes:{authorization:'/oauth/authorize',token:'/oauth/token',userinfo:'/oauth/userinfo',jwks:'/oauth/jwks'},
    clients:Object.entries(clients).map(([site,client_id])=>({
      client_id,token_endpoint_auth_method:'none',grant_types:['authorization_code'],
      response_types:['code'],redirect_uris:['https://'+site+(callbacks[site]??'/auth/callback/biziops')],
      ...(site==='bzops.net' && {post_logout_redirect_uris:['https://bzops.net/']})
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
      // The saved authorization ends before the grant does. Ask for a new one instead of showing nothing.
      if(found && readers.includes(client.clientId) && !result?.consent && !await delegated.find(grantId))return undefined;
      if(found || client.clientId!==clients['pilrs.org'])return found || undefined;
      const grant=new oidc.Grant({accountId:session.accountId,clientId:client.clientId});
      grant.addOIDCScope('openid profile email');
      await grant.save();
      return grant;
    },
    // Ask RE8CH again after an hour: an account closed there must not keep signing in here.
    ttl:{Session:3600,Interaction:600,Grant:12*3600,AccessToken:3600,IdToken:600,AuthorizationCode:60},
  });
  // Behind the edge Worker, which names the protocol itself and lets nobody else do so.
  oidc.proxy=proxy;
  const handle=oidc.callback();
  async function saveDelegation(headers,grantId,sub,user){
    const access=await delegatedAccess(sites,env,host,headers);
    if(!access || !user || (await subject(user))!==sub)return false;
    const cookie=headers.cookie.split(/; */).filter(x=>/^__Host-(session|access)=/.test(x)).join('; ');
    await delegated.upsert(grantId,{cookie,sub,grantId},access.exp-Math.floor(Date.now()/1000));
    return true;
  }
  async function bearerAccess(req,allows,scope){
    const bearer=/^Bearer ([^ ]+)$/i.exec(req.headers.authorization||'');
    const token=bearer && await oidc.AccessToken.find(bearer[1]);
    if(!token || !allows(token.clientId) || (scope && !token.scopes.has(scope)))return {status:403};
    const saved=token.grantId && await delegated.find(token.grantId);
    if(!saved || saved.sub!==token.accountId)return {status:403};
    const access=await delegatedAccess(sites,env,host,{cookie:saved.cookie});
    return access ? {access} : {status:401};
  }
  const ledger=(rpc,access,body)=>fetch(sites.ledger+rpc,{method:'POST',redirect:'error',
    headers:{'Content-Type':'application/json',Authorization:'Bearer '+access.token},
    body,signal:AbortSignal.timeout(8000)});
  async function bifurcateRead(req,res,read){
    const reader='https://bifurc.org';
    const headers={'Cache-Control':'no-store','Content-Type':'application/json',Vary:'Origin',
      ...(req.headers.origin===reader && {'Access-Control-Allow-Origin':reader})};
    if(req.method==='OPTIONS'){
      res.writeHead(204,{...headers,'Access-Control-Allow-Methods':'GET','Access-Control-Allow-Headers':'Authorization','Access-Control-Max-Age':'600'}).end();return;
    }
    if(req.method!=='GET'){res.writeHead(405,{...headers,Allow:'GET, OPTIONS'}).end();return}
    const {access,status}=await bearerAccess(req,client=>hubs.includes(client),readScope);
    if(!access){res.writeHead(status,headers).end();return}
    try{
      const body=await read(async(rpc,args={})=>{
        const r=await ledger(rpc,access,JSON.stringify(args));
        if(!r.ok)throw Error(rpc+' '+r.status);
        return r.json();
      });
      res.writeHead(200,headers).end(JSON.stringify(body));
    }catch{res.writeHead(502,headers).end()}
  }
  return follow(async (req,res)=>{
    try {
      if (req.headers.host!==host) {res.writeHead(400).end();return}
      const url=new URL(req.url,origin);
      if(url.origin!==origin){res.writeHead(400).end();return}
      if(url.pathname===readPaths.applications)return await bifurcateRead(req,res,applications);
      if(url.pathname===readPaths.usage)return await bifurcateRead(req,res,usage);
      if(url.pathname.startsWith('/identity/rpc/')){
        const rpc=url.pathname.slice('/identity/rpc/'.length);
        if(req.method!=='POST'||!Object.values(ledgerCalls).flat().includes(rpc)){res.writeHead(403).end();return}
        const {access,status}=await bearerAccess(req,client=>Boolean(ledgerCalls[client]?.includes(rpc)));
        if(!access){res.writeHead(status).end();return}
        const chunks=[];let size=0;
        for await(const b of req){size+=b.length;if(size>32768){res.writeHead(413).end();return}chunks.push(b)}
        const result=await ledger(rpc,access,Buffer.concat(chunks));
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
          const choice=chooseUpstream(res,url,sites.sites[host],params.bz_domain,params.client_id===clients['srn.observer']);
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
      const reads=readers.includes(params.client_id);
      const storage=params.client_id===clients['stsil.com'];
      let user=null;
      if(reads||storage){
        const r=await call(origin+'/auth/session');
        user=r.ok && (await r.json()).user;
        // Sign in again once when the saved authorization ended. Without it the sign-in still works, but reads do not.
        if(reads && !match[2] && !await delegatedAccess(sites,env,host,req.headers))
          return await send(await call(origin+'/auth/start?'+new URLSearchParams({source:'re8ch',pinned:'1',return_to:'/interaction/'+info.uid+'/finish'})));
      }
      const grant=info.grantId ? await oidc.Grant.find(info.grantId) :
        new oidc.Grant({accountId:session.accountId,clientId:params.client_id});
      grant.addOIDCScope('openid profile email'+(hubs.includes(params.client_id)?' '+readScope:''));
      const grantId=await grant.save();
      if((reads||storage) && !await saveDelegation(req.headers,grantId,session.accountId,user) && storage)
        throw Error('no matching storage authorization');
      return await oidc.interactionFinished(req,res,{consent:{grantId}},{mergeWithLastSubmission:true});
    }catch{if(!res.headersSent)res.writeHead(503,{'Cache-Control':'no-store'});res.end()}
  },origin);
}

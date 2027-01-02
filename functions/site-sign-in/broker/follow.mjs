// A sign-in passes several steps of this issuer, and each one answers with a redirect to the next.
// Far from the cluster every redirect costs the person about half a second. Steps that follow each
// other on this origin are taken here instead, with the cookies that the browser would have sent.
// Whenever a step cannot be taken here, the browser gets the redirect as before.
import {ServerResponse} from 'node:http';

const flow='__Host-flow',flowSeconds=600;
const entry=/^\/(oauth\/authorize|interaction|auth\/callback)(\/|$)/;
const step=/^\/(interaction|oauth\/authorize)\/([\w-]+)(\/finish)?$/;

class Reply extends ServerResponse {
  chunks=[];
  writeHead(status,headers={}){
    this.statusCode=status;
    for(const [name,value] of Object.entries(headers))this.setHeader(name,value);
    return this;
  }
  write(chunk){this.chunks.push(Buffer.from(chunk));return true}
  end(chunk){
    if(this.finished)return this;
    if(chunk && typeof chunk!=='function')this.write(chunk);
    this.finished=true;
    this.done();
    return this;
  }
}

const within=(path,scope)=>scope==='/' || path===scope || path.startsWith(scope+'/');
function parse(text){
  const [pair,...attributes]=text.split(/; */);
  const at=pair.indexOf('='),read=name=>attributes.find(a=>a.toLowerCase().startsWith(name+'='))?.slice(name.length+1);
  const value=pair.slice(at+1),age=read('max-age'),until=read('expires');
  return {name:pair.slice(0,at),value,text,path:read('path')||'/',
    gone:!value || (age!==undefined ? Number(age)<=0 : until!==undefined && Date.parse(until)<=Date.now())};
}

// The cookies of one chain: those the browser sent, those of a sign-in it started earlier, and those
// that the steps set since. A later one replaces an earlier one of the same name and path.
function cookies(header=''){
  const sent=new Map(),set=new Map();
  let started=[];
  for(const pair of header.split(/; */)){
    const at=pair.indexOf('=');
    if(at<1)continue;
    const name=pair.slice(0,at),value=pair.slice(at+1);
    if(name!==flow){sent.set(name,value);continue}
    try{
      const found=JSON.parse(Buffer.from(value,'base64url'));
      started=found.filter(([path,name,value])=>step.test(path) && /^_interaction[\w.]*$/.test(name) && /^[\w-]+$/.test(value));
    }catch{}
  }
  return {
    had:started.length>0,
    add:text=>{const c=parse(text);set.delete(c.name+' '+c.path);set.set(c.name+' '+c.path,c)},
    at(path){
      const found=new Map(sent);
      for(const [scope,name,value] of started)if(within(path,scope))found.set(name,value);
      for(const c of set.values())if(within(path,c.path)){if(c.gone)found.delete(c.name);else found.set(c.name,c.value)}
      return found;
    },
    // The library limits the cookies of a step to its own address. The answer of RE8CH arrives at
    // another address, so what is needed there goes along once more. The values are signed already.
    result(){
      const all=[...set.values()].map(c=>c.text);
      const open=[...set.values()].find(c=>c.name==='_interaction_resume' && !c.gone);
      const ended=[...set.values()].some(c=>c.name==='_interaction_resume' && c.gone);
      const attributes='; Path=/; Secure; HttpOnly; SameSite=Lax; Max-Age=';
      if(open){
        const mine=[...set.values()].filter(c=>!c.gone && step.exec(c.path)?.[2]===open.value).map(c=>[c.path,c.name,c.value]);
        all.push(flow+'='+Buffer.from(JSON.stringify(mine)).toString('base64url')+attributes+flowSeconds);
      }else if(ended && this.had)all.push(flow+'='+attributes+'0');
      return all;
    },
  };
}

export const follow=(handle,origin)=>async(req,res)=>{
  if(req.method!=='GET' || !entry.test(req.url.split('?')[0]))return handle(req,res);
  const jar=cookies(req.headers.cookie);
  let from=null,reply;
  for(let hops=0;;hops++){
    const last=reply;
    reply=new Reply(req);
    await new Promise((done,failed)=>{reply.done=done;Promise.resolve(handle(req,reply)).catch(failed)});
    // A page that asks the person something belongs to its own address.
    if(from?.[1]==='interaction' && !from[3] && reply.statusCode===200){reply=last;break}
    for(const text of [reply.getHeader('set-cookie') ?? []].flat())jar.add(text);
    const location=reply.getHeader('location');
    if(![302,303].includes(reply.statusCode) || !location || hops>7)break;
    const next=new URL(location,origin);
    from=next.origin===origin && step.exec(next.pathname);
    if(!from)break;
    const mine=jar.at(next.pathname);
    // Another tab started a sign-in since: only the browser knows the cookies of this one.
    if(mine.get(from[1]==='interaction'?'_interaction':'_interaction_resume')!==from[2])break;
    req.url=next.pathname+next.search;
    req.headers.cookie=[...mine].map(c=>c.join('=')).join('; ');
  }
  const headers=reply.getHeaders();
  delete headers['set-cookie'];
  const set=jar.result();
  res.writeHead(reply.statusCode,{...headers,...(set.length && {'set-cookie':set})}).end(Buffer.concat(reply.chunks));
};

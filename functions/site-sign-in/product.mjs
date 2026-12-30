// Product-side Node adapter for a TLS-terminating ingress. Mount one tenant only.
import {createServer} from 'node:http';
import {readFileSync} from 'node:fs';
import {signIn} from './worker.mjs';
const config=JSON.parse(readFileSync(process.env.SITE_CONFIG,'utf8'));
const [host]=Object.keys(config.sites);
const site=config.sites[host];
if(Object.keys(config.sites).length!==1 || site.defaultSource!=='biziops' ||
   Object.keys(site.clients).join()!=='biziops' || config.sources.biziops.issuer!=='https://bzops.net' ||
   !process.env.AUTH_COOKIE_KEY) throw Error('invalid product deployment');
const identity=signIn(config);
createServer(async(req,res)=>{
  if(req.url==='/ready'){res.writeHead(204).end();return}
  try{
    if(req.headers.host!==host || !req.url.startsWith('/auth/')){res.writeHead(404).end();return}
    const url=new URL(req.url,'https://'+host);
    if(url.host!==host||!url.pathname.startsWith('/auth/')){res.writeHead(400).end();return}
    const result=await identity.fetch(new Request(url,{method:req.method,headers:req.headers}),process.env);
    res.writeHead(result.status,{...Object.fromEntries(result.headers),'set-cookie':result.headers.getSetCookie()});
    res.end(await result.text());
  }catch{res.writeHead(503).end()}
}).listen(8080);

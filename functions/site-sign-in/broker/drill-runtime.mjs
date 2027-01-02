// Starts the bundle of drill-edge.mjs in the local Workers runtime. What the issuer asks of
// other services goes to the fixtures of the drill.
import {createRequire} from 'node:module';
const {Miniflare,Response:Answer}=createRequire(import.meta.url)('miniflare');

export async function start(bindings,upstream){
  const mf=new Miniflare({
    modules:true,scriptPath:process.env.EDGE,compatibilityDate:'2026-08-04',
    durableObjects:{ISSUER:{className:'Issuer',useSQLite:true}},bindings:{...bindings,ISSUER_LOCATION:'weur'},
    async outboundService(request){
      const sent=['GET','HEAD'].includes(request.method)?undefined:await request.text();
      const r=await upstream(request.url,{method:request.method,headers:{Authorization:request.headers.get('authorization')},body:sent});
      return new Answer(await r.text(),{status:r.status,headers:[...r.headers]});
    },
  });
  await mf.ready;
  const send=(url,options)=>mf.dispatchFetch(url,{redirect:'manual',...options});
  return {
    async handle(req,res){
      const chunks=[];for await(const b of req)chunks.push(b);
      const headers=Object.entries(req.headers).filter(([name])=>!['host','connection','content-length','transfer-encoding'].includes(name));
      const r=await send('https://bzops.net'+req.url,{method:req.method,headers,body:chunks.length?Buffer.concat(chunks):undefined});
      const back=Object.fromEntries([...r.headers].filter(([name])=>!['set-cookie','content-length','content-encoding','transfer-encoding'].includes(name)));
      res.writeHead(r.status,{...back,'set-cookie':r.headers.getSetCookie()}).end(Buffer.from(await r.arrayBuffer()));
    },
    forget:kind=>send('https://bzops.net/',{headers:{'x-drill-forget':kind}}),
    end:()=>mf.dispose(),
  };
}

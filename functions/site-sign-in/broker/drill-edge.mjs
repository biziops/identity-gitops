// For the drill only: the edge issuer, and a way to end what it stored.
import edge,{Issuer as Live} from './edge.mjs';
export class Issuer extends Live {
  forget(kind){this.ctx.storage.sql.exec('delete from oidc_objects where kind=?',kind)}
}
export default {
  fetch(request,env,ctx){
    const kind=request.headers.get('x-drill-forget');
    if(!kind)return edge.fetch(request,env,ctx);
    return env.ISSUER.get(env.ISSUER.idFromName('https://bzops.net')).forget(kind).then(()=>new Response(null,{status:204}));
  },
};

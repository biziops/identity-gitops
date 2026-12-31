import {createServer} from 'node:https';
import {readFileSync} from 'node:fs';
import {Pool} from 'pg';
import {postgresAdapter} from './store.mjs';
import {issuer} from './issuer.mjs';
import sites from './upstreams.json' with {type:'json'};
const {env}=process;
function required(name){if(!env[name])throw Error('Missing '+name);return env[name]}
const read=name=>readFileSync(required(name),'utf8');
const pool=new Pool({connectionString:required('DATABASE_URL')});
await pool.query('select 1 from oidc_objects limit 0');
sites.sites['bzops.net'].clients.re8ch=required('UPSTREAM_CLIENT_ID');
required('AUTH_COOKIE_KEY');
if(env.FIREBASE_PROJECT_ID){
  const id=env.FIREBASE_PROJECT_ID;
  const site=sites.sites['bzops.net'];
  sites.sources.firebase={issuer:'https://securetoken.google.com/'+id};
  site.clients.firebase=id;
  site.domains[id+'.firebaseapp.com']='firebase';
  if(env.LINK_HOST!=='bzops.net')throw Error('registry required');
  for(const key of ['FIREBASE_PROJECT_NUMBER','FIREBASE_WEB_API_KEY','LINK_RPC_TOKEN','LINK_RPC_URL'])required(key);
}
async function primarySubject(globalId, primaryIssuer){
  const {rows}=await pool.query('select identity_registry.primary_subject($1,$2) as sub',[globalId,primaryIssuer]);
  return rows[0]?.sub;
}
const handler=issuer({sites,env,primarySubject,adapter:postgresAdapter(pool),
  jwks:JSON.parse(read('SIGNING_JWKS_FILE')),keys:JSON.parse(read('COOKIE_KEYS_FILE'))});
setInterval(()=>pool.query('DELETE FROM oidc_objects WHERE expires_at < now()')
  .catch(()=>console.error('OIDC expiry cleanup failed')),60000).unref();
createServer({cert:read('TLS_CERT_FILE'),key:read('TLS_KEY_FILE')},handler).listen(8443);

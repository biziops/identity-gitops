// The store of postgresAdapter for a Durable Object: its own SQLite, next to the code.
export function sqliteAdapter(storage) {
  const sql=storage.sql;
  sql.exec(`create table if not exists oidc_objects (kind text not null, id text not null, payload text not null,
    expires_at integer not null, uid text, grant_id text, primary key(kind,id))`);
  sql.exec('create index if not exists oidc_uid on oidc_objects (kind,uid)');
  sql.exec('create index if not exists oidc_grants on oidc_objects (grant_id)');
  sql.exec('create index if not exists oidc_expiry on oidc_objects (expires_at)');
  const now=()=>Date.now();
  const read=(where,...values)=>{
    const [row]=sql.exec(`select payload from oidc_objects where ${where} and expires_at>? limit 1`,...values,now()).toArray();
    return row && JSON.parse(row.payload);
  };
  class Adapter {
    constructor(kind){this.kind=kind}
    async upsert(id,payload,ttl){
      if (!Number.isFinite(ttl)) throw Error('finite ttl required');
      sql.exec(`insert into oidc_objects values (?,?,?,?,?,?) on conflict(kind,id) do update set
        payload=excluded.payload,expires_at=excluded.expires_at,uid=excluded.uid,grant_id=excluded.grant_id`,
        this.kind,id,JSON.stringify(payload),Math.floor(now()+ttl*1000),payload.uid??null,payload.grantId??null);
    }
    async find(id){return read('kind=? and id=?',this.kind,id)}
    async findByUid(uid){return read('kind=? and uid=?',this.kind,uid)}
    async findByUserCode(code){return read("kind=? and json_extract(payload,'$.userCode')=?",this.kind,code)}
    // No await between reading and writing, so a code can be used once only.
    async consume(id){
      const found=read('kind=? and id=?',this.kind,id);
      if(!found || 'consumed' in found)throw Error('already consumed');
      sql.exec('update oidc_objects set payload=? where kind=? and id=?',
        JSON.stringify({...found,consumed:Math.floor(now()/1000)}),this.kind,id);
    }
    async destroy(id){sql.exec('delete from oidc_objects where kind=? and id=?',this.kind,id)}
    async revokeByGrantId(id){sql.exec('delete from oidc_objects where grant_id=?',id)}
  }
  return {Adapter,sweep:()=>sql.exec('delete from oidc_objects where expires_at<=?',now())};
}

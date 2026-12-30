export function postgresAdapter(pool) {
  return class Adapter {
    constructor(kind){this.kind=kind}
    async upsert(id,payload,ttl){
      if (!Number.isFinite(ttl)) throw Error('finite ttl required');
      await pool.query(`insert into oidc_objects values ($1,$2,$3,now()+$4*interval '1 second')
        on conflict(kind,id) do update set payload=excluded.payload,expires_at=excluded.expires_at`,
        [this.kind,id,payload,ttl]);
    }
    async read(predicate,value){
      const {rows}=await pool.query(`select payload from oidc_objects where kind=$1 and ${predicate}=$2 and expires_at>now()`,[this.kind,value]);
      return rows[0]?.payload;
    }
    find(id){return this.read('id',id)}
    findByUid(uid){return this.read("payload->>'uid'",uid)}
    findByUserCode(code){return this.read("payload->>'userCode'",code)}
    async consume(id){
      const {rowCount}=await pool.query(`update oidc_objects set payload=payload||jsonb_build_object('consumed',floor(extract(epoch from now())))
        where kind=$1 and id=$2 and not payload ? 'consumed' and expires_at>now()`,[this.kind,id]);
      if(rowCount!==1)throw Error('already consumed');
    }
    async destroy(id){await pool.query('delete from oidc_objects where kind=$1 and id=$2',[this.kind,id])}
    async revokeByGrantId(id){await pool.query("delete from oidc_objects where payload->>'grantId'=$1",[id])}
  };
}

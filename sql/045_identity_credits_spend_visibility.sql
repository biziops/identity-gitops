-- Apply to re8ch_identity as supabase_admin after 042_identity_credits_ledger.sql.
begin;

create table if not exists credits.spend_attribution (
  transaction_id uuid primary key references credits.transactions(id) on delete restrict,
  actor_id uuid not null references auth.users(id) on delete restrict
);
create index if not exists credits_spend_attribution_actor on credits.spend_attribution(actor_id);
create index if not exists credits_transactions_spend_date on credits.transactions(created_at desc, id desc) where kind = 'spend';
drop trigger if exists credits_spend_attribution_immutable on credits.spend_attribution;
create trigger credits_spend_attribution_immutable before update or delete on credits.spend_attribution
for each row execute function credits.no_mutation();

create or replace function api.credits_quote_accept(p_quote uuid) returns jsonb
language plpgsql security definer set search_path=credits,pg_catalog,pg_temp as $$
declare v_quote credits.quotes; v_revenue uuid; v_tx uuid; v_actor uuid := auth.uid();
begin
  select * into v_quote from credits.quotes where id=p_quote for update;
  if not found or not credits.can_use(v_quote.wallet_id,v_actor,true) then raise exception 'quote access denied'; end if;
  if v_quote.expires_at<=now() and v_quote.accepted_at is null then raise exception 'quote expired'; end if;
  select id into v_revenue from credits.wallets where system_name='revenue';
  v_tx:=credits.post('spend',p_quote::text,null,v_quote.wallet_id,v_revenue,v_quote.credits_amount,false);
  if v_quote.accepted_at is null then
    insert into credits.spend_attribution(transaction_id,actor_id) values(v_tx,v_actor);
  end if;
  update credits.quotes set accepted_at=coalesce(accepted_at,now()) where id=p_quote;
  return jsonb_build_object('quoteId',p_quote,'transactionId',v_tx,'credits',v_quote.credits_amount);
end $$;

create or replace function api.credits_spend_scopes() returns jsonb
language sql stable security definer set search_path=pg_catalog,pg_temp as $$
  select jsonb_build_object(
    'platformAdmin',core.is_platform_admin(auth.uid()),
    'organizations',coalesce((select jsonb_agg(jsonb_build_object(
      'tenantRef',o.tenant_ref,'displayName',o.display_name) order by o.display_name,o.tenant_ref)
      from core.organizations o where o.kind='enterprise' and o.status='active'
        and (core.is_platform_admin(auth.uid()) or exists (
          with recursive ancestors as (
            select x.tenant_ref,x.parent_ref,0 depth from core.organizations x where x.tenant_ref=o.tenant_ref and x.status='active'
            union all
            select p.tenant_ref,p.parent_ref,a.depth+1 from core.organizations p join ancestors a on p.tenant_ref=a.parent_ref
              where p.status='active' and a.depth<50
          ) select 1 from ancestors a join core.organization_members m on m.tenant_ref=a.tenant_ref
          where a.tenant_ref<>'admin' and m.user_id=auth.uid() and m.status='active' and m.role in ('owner','admin','billing')
        ))),'[]'::jsonb))
$$;

create or replace function api.credits_spend_report(
  p_scope text default 'mine', p_tenant_ref text default null, p_days integer default 30,
  p_before timestamptz default null, p_before_id uuid default null, p_limit integer default 50
) returns jsonb language plpgsql stable security definer set search_path=pg_catalog,pg_temp as $$
declare v_actor uuid:=auth.uid(); v_admin boolean; v_rows jsonb; v_total bigint; v_unattributed bigint;
        v_by_user jsonb; v_by_org jsonb; v_items jsonb; v_more boolean;
begin
  if v_actor is null then raise exception 'authentication required' using errcode='42501'; end if;
  if p_scope is null or p_scope not in ('mine','organization','all')
      or p_days is null or p_days not in (7,30,90)
      or p_limit is null or p_limit not between 1 and 100
      or (p_before is null) <> (p_before_id is null) then
    raise exception 'invalid report parameters' using errcode='22023';
  end if;
  v_admin:=core.is_platform_admin(v_actor);
  if p_scope='all' then
    if not v_admin then raise exception 'permission denied' using errcode='42501'; end if;
    perform core.require_admin_step_up();
  elsif p_scope='organization' then
    if p_tenant_ref is null or not exists (
      select 1 from core.organizations o where o.tenant_ref=p_tenant_ref and o.kind='enterprise' and o.status='active'
    ) then raise exception 'organization unavailable' using errcode='42501'; end if;
    if not exists (
      with recursive ancestors as (
        select o.tenant_ref,o.parent_ref,0 depth from core.organizations o where o.tenant_ref=p_tenant_ref and o.status='active'
        union all
        select p.tenant_ref,p.parent_ref,a.depth+1 from core.organizations p join ancestors a on p.tenant_ref=a.parent_ref
        where p.status='active' and a.depth<50
      ) select 1 from ancestors a join core.organization_members m on m.tenant_ref=a.tenant_ref
      where a.tenant_ref<>'admin' and m.user_id=v_actor and m.status='active' and m.role in ('owner','admin','billing')
    ) then
      if not v_admin then raise exception 'organization billing access denied' using errcode='42501'; end if;
      perform core.require_admin_step_up();
    end if;
  end if;

  with recursive children as (
    select tenant_ref,0 depth from core.organizations where tenant_ref=p_tenant_ref and kind='enterprise' and status='active'
    union all
    select o.tenant_ref,c.depth+1 from core.organizations o join children c on o.parent_ref=c.tenant_ref
      where o.kind='enterprise' and o.status='active' and c.depth<50
  ), spends as (
    select t.id,t.created_at,w.owner_kind,w.tenant_ref,coalesce(o.display_name,w.tenant_ref) organization_name,
      coalesce(a.actor_id,w.user_id) actor_id,q.service_ref,-e.amount credits
    from credits.transactions t join credits.entries e on e.transaction_id=t.id and e.amount<0
      join credits.wallets w on w.id=e.wallet_id
      left join credits.spend_attribution a on a.transaction_id=t.id
      left join credits.quotes q on q.id=(case when t.source_ref ~ '^[0-9a-f-]{36}$' then t.source_ref::uuid else null end)
      left join core.organizations o on o.tenant_ref=w.tenant_ref
    where t.kind='spend' and t.created_at>=now()-make_interval(days=>p_days) and t.created_at<=now()
      and (
        (p_scope='all' and w.owner_kind in ('personal','organization'))
        or (p_scope='mine' and coalesce(a.actor_id,w.user_id)=v_actor)
        or (p_scope='organization' and w.owner_kind='organization' and w.tenant_ref in (select tenant_ref from children))
      )
  ), named as (
    select s.*,u.email actor_email from spends s left join auth.users u on u.id=s.actor_id
  )
  select coalesce(sum(credits),0),coalesce(sum(credits) filter(where actor_id is null),0),
    coalesce((select jsonb_agg(jsonb_build_object('userId',x.actor_id,'email',x.actor_email,'credits',x.credits)
      order by x.credits desc) from (select actor_id,max(actor_email) actor_email,sum(credits) credits from named
        group by actor_id) x),'[]'::jsonb),
    coalesce((select jsonb_agg(jsonb_build_object('tenantRef',x.tenant_ref,'name',x.organization_name,'credits',x.credits)
      order by x.credits desc) from (select tenant_ref,max(organization_name) organization_name,sum(credits) credits
        from named where tenant_ref is not null group by tenant_ref) x),'[]'::jsonb),
    coalesce((select jsonb_agg(jsonb_build_object('id',x.id,'createdAt',x.created_at,'tenantRef',x.tenant_ref,
      'organizationName',x.organization_name,'userId',x.actor_id,'email',x.actor_email,
      'serviceRef',x.service_ref,'credits',x.credits) order by x.created_at desc,x.id desc)
      from (select * from named where p_before is null or (created_at,id)<(p_before,p_before_id)
        order by created_at desc,id desc limit p_limit) x),'[]'::jsonb),
    (select count(*)>p_limit from (select 1 from named where p_before is null or (created_at,id)<(p_before,p_before_id)
      limit p_limit+1) x)
  into v_total,v_unattributed,v_by_user,v_by_org,v_items,v_more from named;
  return jsonb_build_object('scope',p_scope,'tenantRef',p_tenant_ref,'days',p_days,'totalCredits',v_total,
    'unattributedCredits',v_unattributed,'byUser',v_by_user,'byOrganization',v_by_org,
    'items',v_items,'hasMore',v_more);
end $$;

alter table credits.spend_attribution owner to supabase_admin;
alter function api.credits_quote_accept(uuid) owner to supabase_admin;
alter function api.credits_spend_scopes() owner to supabase_admin;
alter function api.credits_spend_report(text,text,integer,timestamptz,uuid,integer) owner to supabase_admin;
revoke all on credits.spend_attribution from public,anon,authenticated,credits_worker;
revoke all on function api.credits_spend_scopes(),api.credits_spend_report(text,text,integer,timestamptz,uuid,integer) from public,anon;
grant execute on function api.credits_spend_scopes(),api.credits_spend_report(text,text,integer,timestamptz,uuid,integer) to authenticated;
commit;

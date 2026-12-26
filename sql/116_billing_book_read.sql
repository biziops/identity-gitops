-- Apply in re8ch_billing. Read-only book RPCs for Catalog's book area (biziops/identity-gitops#514,
-- contracts/book-read.md). Nothing here posts, locks or changes a balance.
--
-- The native book is the distributor's book. A person or organization sees it from its own side
-- (the Bifurcate rule, biziops/account-books#8): its wallets and quota escrows become its assets,
-- and the rest of each transaction is summarised by kind as consumption, gross service income with
-- the platform fee, refunds, purchases or payouts. No split is copied. Other parties' accounts
-- never appear by id in a participant view.
begin;
set local lock_timeout='3s';

create function billing.book_atoms(p_num bigint,p_denom bigint,p_scale integer) returns numeric
language sql immutable strict set search_path=pg_catalog,pg_temp as $$
 select div(p_num::numeric*(10::numeric^p_scale)::bigint,p_denom)
$$;

-- Participant chart groups. Derived accounts are qualified by unit so units never mix.
create function billing.book_groups() returns table(key text,parent text,code text,name text,type text)
language sql immutable set search_path=pg_catalog,pg_temp as $$
 values ('p:assets',null,'P1000','资产','ASSET'),
        ('p:wallets','p:assets','P1100','Credit 钱包','ASSET'),
        ('p:quotas','p:assets','P1120','配额预留','ASSET'),
        ('p:equity',null,'P3000','权益','EQUITY'),
        ('p:income-root',null,'P4000','收入','INCOME'),
        ('p:expense-root',null,'P5000','费用','EXPENSE')
$$;
create function billing.book_derived() returns table(base text,parent text,code text,name text,type text)
language sql immutable set search_path=pg_catalog,pg_temp as $$
 values ('p:source','p:equity','P3100','Credit 购入与赠送','EQUITY'),
        ('p:payout','p:equity','P3200','Credit 兑出','EQUITY'),
        ('p:exchange','p:equity','P3300','Credit 兑换','EQUITY'),
        ('p:other','p:equity','P3900','其他调整','EQUITY'),
        ('p:income','p:income-root','P4110','服务收入','INCOME'),
        ('p:refunds','p:income-root','P4910','服务退款','INCOME'),
        ('p:consumption','p:expense-root','P5110','服务消耗','EXPENSE'),
        ('p:fee','p:expense-root','P5210','平台费','EXPENSE')
$$;

-- The caller's own native accounts for a participant scope. p_org is resolved by Identity from
-- the live active organization, never taken from a browser.
create function billing.book_own(p_actor uuid,p_scope text,p_org text)
returns table(account_id uuid,key text,parent text,code text,name text,role text,unit text,scale integer,quota uuid)
language sql stable security definer set search_path=pg_catalog,pg_temp as $$
 with wallets as (
  select a.id,a.unit,u.minor_scale from billing.accounts a join billing.credit_units u on u.unit=a.unit
  where (p_scope='personal' and a.owner_kind='personal' and a.owner_ref=p_actor::text)
     or (p_scope='organization' and p_org is not null and a.owner_kind='organization' and a.owner_ref=p_org))
 select w.id,'p:wallet:'||w.id,'p:wallets','P1110','Credit 可用 · '||w.unit,'consumer-wallet',w.unit,w.minor_scale,null::uuid
 from wallets w
 union all
 select q.escrow_account,'p:quota:'||q.id,'p:quotas','P1120','配额预留 · '||m.name||' '||m.revision,'quota-escrow',w.unit,w.minor_scale,q.id
 from bifurcate_metering.quotas q join wallets w on w.id=q.consumer_account
 join bifurcate_metering.models m on m.id=q.model_id
$$;

-- Every posting row visible in a scope, debit-positive, in atoms of its unit.
create function billing.book_rows(p_actor uuid,p_scope text,p_org text)
returns table(key text,tx text,split text,posted timestamptz,num text,kind text,source_ref text,
 reconcile text,unit text,scale integer,atoms numeric,own boolean)
language plpgsql stable security definer set search_path=pg_catalog,pg_temp as $$
begin
 if p_scope='distributor' then
  return query
  select s.account_guid::text,t.guid::text,s.guid::text,t.post_date at time zone 'UTC',t.num::text,
   coalesce(r.kind,'posting'),r.source_ref,s.reconcile_state::text,c.mnemonic::text,
   round(log(10,c.fraction))::integer,div(s.quantity_num::numeric*c.fraction,s.quantity_denom),true
  from gnucash.splits s join gnucash.transactions t on t.guid=s.tx_guid
  join gnucash.accounts a on a.guid=s.account_guid join gnucash.commodities c on c.guid=a.commodity_guid
  left join billing.gnc_transfer_refs r on r.transaction_guid=t.guid;
  return;
 end if;
 if p_scope not in ('personal','organization') then raise insufficient_privilege; end if;
 return query
 with own as (select * from billing.book_own(p_actor,p_scope,p_org)),
 mine as materialized (
  select o.key,t.guid::text tx,s.guid::text split,t.post_date at time zone 'UTC' posted,t.num::text num,
   coalesce(r.kind,'posting') kind,r.source_ref,s.reconcile_state::text reconcile,o.unit,o.scale,
   -billing.book_atoms(s.quantity_num,s.quantity_denom,o.scale) atoms
  from own o join billing.gnc_accounts g on g.billing_account_id=o.account_id
  join gnucash.splits s on s.account_guid=g.account_guid join gnucash.transactions t on t.guid=s.tx_guid
  left join billing.gnc_transfer_refs r on r.transaction_guid=t.guid
 ), residual as (
  select m.tx,m.posted,m.num,m.kind,m.source_ref,m.unit,m.scale,sum(m.atoms) s
  from mine m group by m.tx,m.posted,m.num,m.kind,m.source_ref,m.unit,m.scale having sum(m.atoms)<>0
 ), classified as (
  select x.*,c.amount::numeric fee from residual x
  left join billing.gnc_transfer_refs c on x.source_ref ~ ':provider$'
   and c.source_ref=regexp_replace(x.source_ref,':provider$',':platform')
 ), derived as (
  select x.tx,x.posted,x.num,x.kind,x.source_ref,x.unit,x.scale,d.base,d.atoms
  from classified x cross join lateral (
   select * from (values
    -- provider side of a settlement: gross income, platform fee as an expense
    ('p:fee',case when x.kind='settle' and x.s>0 and x.fee is not null then x.fee end),
    ('p:income',case when x.kind='settle' and x.s>0 then -(x.s+coalesce(x.fee,0)) end),
    -- provider side of a refund: gross refund, fee returned
    ('p:fee',case when x.kind='refund' and x.s<0 and x.fee is not null then -x.fee end),
    ('p:refunds',case when x.kind='refund' and x.s<0 then -x.s+coalesce(x.fee,0) end),
    -- consumer side
    ('p:consumption',case when (x.kind in ('settle','usage') and x.s<0) or (x.kind='refund' and x.s>0) then -x.s end),
    ('p:source',case when x.kind in ('purchase','adjustment') and x.s>0 then -x.s end),
    ('p:payout',case when x.kind in ('purchase','adjustment') and x.s<0 then -x.s end),
    ('p:exchange',case when x.kind='exchange' then -x.s end),
    ('p:other',case when x.kind not in ('settle','usage','refund','purchase','adjustment','exchange')
                      or (x.kind='usage' and x.s>0) then -x.s end)
   ) v(base,atoms) where v.atoms is not null and v.atoms<>0) d
 )
 select m.key,m.tx,m.split,m.posted,m.num,m.kind,m.source_ref,m.reconcile,m.unit,m.scale,m.atoms,true from mine m
 union all
 select d.base||':'||d.unit,d.tx,d.tx||':'||d.base,d.posted,d.num,d.kind,d.source_ref,'n',d.unit,d.scale,d.atoms,false
 from derived d;
end $$;

create function billing.book_chart(p_actor uuid,p_scope text,p_org text)
returns table(key text,parent text,code text,name text,type text,role text,unit text,scale integer,placeholder boolean)
language plpgsql stable security definer set search_path=pg_catalog,pg_temp as $$
begin
 if p_scope='distributor' then
  return query
  select a.guid::text,nullif(a.parent_guid,(select root_guid from billing.gnc_book_control))::text,a.code::text,a.name::text,
   a.account_type::text,null::text,c.mnemonic::text,round(log(10,c.fraction))::integer,a.placeholder=1
  from gnucash.accounts a join gnucash.commodities c on c.guid=a.commodity_guid
  where a.account_type<>'ROOT';
  return;
 end if;
 return query
 select g.key,g.parent,g.code,g.name,g.type,null::text,null::text,null::integer,true from billing.book_groups() g
 union all
 select o.key,o.parent,o.code,o.name,'ASSET',o.role,o.unit,o.scale,false from billing.book_own(p_actor,p_scope,p_org) o
 union all
 select d.base||':'||u.unit,d.parent,d.code,d.name||' · '||u.unit,d.type,substr(d.base,3),u.unit,u.scale,false
 from billing.book_derived() d
 join (select distinct r.key,r.unit,r.scale from billing.book_rows(p_actor,p_scope,p_org) r where not r.own) u
   on u.key=d.base||':'||u.unit;
end $$;

create function billing.book_period(p_start timestamptz,p_end timestamptz) returns void
language plpgsql immutable set search_path=pg_catalog,pg_temp as $$
begin
 if p_start is null or p_end is null or not isfinite(p_start) or not isfinite(p_end) or p_end<=p_start then
  raise exception 'invalid period' using errcode='22023';
 end if;
end $$;

create function payment_api.book_accounts(p_actor uuid,p_scope text,p_org text,p_start timestamptz,p_end timestamptz)
returns jsonb language plpgsql stable security definer set search_path=pg_catalog,pg_temp as $$
declare result jsonb;
begin
 if p_actor is null then raise insufficient_privilege; end if;
 perform billing.book_period(p_start,p_end);
 with rows as materialized (select * from billing.book_rows(p_actor,p_scope,p_org)),
 sums as (
  select r.key,
   sum(r.atoms) filter (where r.posted<p_start) opening,
   sum(r.atoms) filter (where r.posted>=p_start and r.posted<p_end and r.atoms>0) debit,
   -sum(r.atoms) filter (where r.posted>=p_start and r.posted<p_end and r.atoms<0) credit,
   sum(r.atoms) filter (where r.posted<p_end) closing
  from rows r group by r.key
 ), chart as (select * from billing.book_chart(p_actor,p_scope,p_org))
 select jsonb_build_object('asOf',now(),
  'perspective',case when p_scope='distributor' then 'distributor' else 'participant' end,
  'scope',jsonb_build_object('kind',p_scope,'ref',case p_scope when 'personal' then p_actor::text when 'organization' then p_org end),
  'period',jsonb_build_object('start',p_start,'end',p_end),
  'units',coalesce((select jsonb_agg(distinct jsonb_build_object('unit',c.unit,'scale',c.scale)) from chart c where c.unit is not null),'[]'),
  'accounts',coalesce(jsonb_agg(jsonb_build_object(
   'id',c.key,'parent',c.parent,'code',c.code,'name',c.name,'type',c.type,'role',c.role,'unit',c.unit,'scale',c.scale,
   'placeholder',c.placeholder,'register',not c.placeholder,
   'opening',case when not c.placeholder then coalesce(s.opening,0)::text end,
   'debit',case when not c.placeholder then coalesce(s.debit,0)::text end,
   'credit',case when not c.placeholder then coalesce(s.credit,0)::text end,
   'closing',case when not c.placeholder then coalesce(s.closing,0)::text end)
   order by c.code,c.key),'[]'))
 into result from chart c left join sums s on s.key=c.key;
 return result;
end $$;

-- Cursor: "<posted epoch microseconds>/<row id>", opaque to clients.
create function payment_api.book_register(p_actor uuid,p_scope text,p_org text,p_account text,
 p_start timestamptz,p_end timestamptz,p_filter jsonb,p_cursor text,p_limit integer)
returns jsonb language plpgsql stable security definer set search_path=pg_catalog,pg_temp as $$
declare q text:=nullif(trim(p_filter->>'q'),''); kinds text[]; states text[]; lim integer:=coalesce(p_limit,50);
 c_posted timestamptz; c_id text; result jsonb; acct jsonb;
begin
 if p_actor is null then raise insufficient_privilege; end if;
 perform billing.book_period(p_start,p_end);
 if lim<1 or lim>200 or length(coalesce(q,''))>100 or (p_filter is not null and jsonb_typeof(p_filter)<>'object') then
  raise exception 'invalid register request' using errcode='22023';
 end if;
 if p_filter ? 'kinds' and jsonb_typeof(p_filter->'kinds')='array' then kinds:=array(select jsonb_array_elements_text(p_filter->'kinds')); end if;
 if p_filter ? 'reconcile' and jsonb_typeof(p_filter->'reconcile')='array' then states:=array(select jsonb_array_elements_text(p_filter->'reconcile')); end if;
 if p_cursor is not null then
  if p_cursor !~ '^[0-9]{1,20}/[A-Za-z0-9:._-]{1,200}$' then raise exception 'invalid cursor' using errcode='22023'; end if;
  c_posted:=to_timestamp(split_part(p_cursor,'/',1)::numeric/1000000); c_id:=split_part(p_cursor,'/',2);
 end if;
 select jsonb_build_object('id',c.key,'code',c.code,'name',c.name,'type',c.type,'unit',c.unit,'scale',c.scale)
 into acct from billing.book_chart(p_actor,p_scope,p_org) c where c.key=p_account and not c.placeholder;
 if p_account is not null and acct is null then raise exception 'account not in scope' using errcode='42501'; end if;
 with rows as materialized (select * from billing.book_rows(p_actor,p_scope,p_org)),
 names as (select key,name,type from billing.book_chart(p_actor,p_scope,p_org)),
 running as (
  select r.*,case when p_account is not null then sum(r.atoms) over(partition by r.key order by r.posted,r.split rows unbounded preceding) end balance
  from rows r where p_account is null or r.key=p_account
 ), others as (
  select r.tx,r.key,count(*) over(partition by r.tx) n from rows r
 ), lines as (
  select x.*,
   (select count(*) from rows o where o.tx=x.tx and o.split<>x.split) other_count,
   (select jsonb_build_object('id',case when count(*)=1 then min(o.key) end,
     'label',case when count(*)=1 then min(n.name) else '多个科目' end,
     'type',case when count(*)=1 then min(n.type) end)
    from rows o join names n on n.key=o.key where o.tx=x.tx and o.split<>x.split) other
  from running x
  where x.posted>=p_start and x.posted<p_end
   and (kinds is null or x.kind=any(kinds)) and (states is null or x.reconcile=any(states))
   and (q is null or position(lower(q) in lower(coalesce(x.source_ref,'')||' '||x.num||' '||x.kind))>0
        or exists(select from rows o join names n on n.key=o.key where o.tx=x.tx and position(lower(q) in lower(n.name))>0))
 ), page as (
  select * from lines l where p_cursor is null or (l.posted,l.split)<(c_posted,c_id)
  order by l.posted desc,l.split desc limit lim+1
 )
 select jsonb_build_object('account',acct,
  'count',(select count(*) from lines),
  'next',(select to_char(extract(epoch from p.posted)*1000000,'FM99999999999999999999')||'/'||p.split
          from (select * from page order by posted desc,split desc offset lim-1 limit 1) p
          where (select count(*) from page)>lim),
  'items',coalesce((select jsonb_agg(jsonb_build_object(
    'tx',p.tx,'split',p.split,'posted',p.posted,'num',p.num,'kind',p.kind,'sourceRef',p.source_ref,
    'description',case p.kind when 'settle' then '结算' when 'reserve' then '建立配额' when 'release' then '释放配额'
      when 'refund' then '退款' when 'purchase' then 'Credit 购入' when 'adjustment' then '调整' when 'exchange' then '兑换'
      when 'usage' then '用量扣款' else '记账' end,
    'account',jsonb_build_object('id',p.key,'name',(select n.name from names n where n.key=p.key)),
    'other',p.other||jsonb_build_object('count',p.other_count),
    'debit',greatest(p.atoms,0)::text,'credit',greatest(-p.atoms,0)::text,
    'balance',p.balance::text,'unit',p.unit,'scale',p.scale,'reconcile',p.reconcile)
    order by p.posted desc,p.split desc) from (select * from page order by posted desc,split desc limit lim) p),'[]'))
 into result;
 return result;
end $$;

create function payment_api.book_transaction(p_actor uuid,p_scope text,p_org text,p_tx text)
returns jsonb language plpgsql stable security definer set search_path=pg_catalog,pg_temp as $$
declare ref billing.gnc_transfer_refs; t gnucash.transactions; measurement uuid; ev jsonb; links jsonb; result jsonb;
begin
 if p_actor is null then raise insufficient_privilege; end if;
 if p_tx is null or p_tx !~ '^[0-9a-f]{32}$' then raise exception 'invalid transaction' using errcode='22023'; end if;
 if not exists(select from billing.book_rows(p_actor,p_scope,p_org) r where r.tx=p_tx) then
  raise exception 'transaction not in scope' using errcode='42501';
 end if;
 select * into strict t from gnucash.transactions where guid=p_tx;
 select * into ref from billing.gnc_transfer_refs where transaction_guid=p_tx;
 measurement:=substring(ref.source_ref from '^measurement(?:-refund)?:([0-9a-f-]{36}):')::uuid;
 if measurement is not null then
  select jsonb_build_object('meter',md.meter,'quantity',m.quantity::text,'measurementUnit',md.measurement_unit,
   'modelRevision',md.revision,'model',md.name,'window',jsonb_build_object('start',m.period_start,'end',m.period_end),
   'provenance',m.provenance,'evidenceSha256',m.evidence_sha256)
  into ev from bifurcate_metering.measurements m join bifurcate_metering.quotas q on q.id=m.quota_id
  join bifurcate_metering.models md on md.id=q.model_id where m.id=measurement;
 end if;
 links:=jsonb_build_object(
  'original',case when ref.source_ref like 'measurement-refund:%' then
    (select r.transaction_guid from billing.gnc_transfer_refs r where r.source_ref='measurement:'||measurement||':'||
      case when ref.source_ref ~ ':platform$' then 'platform' else 'provider' end) end,
  'refunds',case when ref.source_ref like 'measurement:%' then coalesce((select jsonb_agg(r.transaction_guid order by r.created_at)
    from billing.gnc_transfer_refs r where r.source_ref like 'measurement-refund:'||measurement||':%'),'[]') else '[]' end,
  'quota',coalesce(substring(ref.source_ref from '^quota:([0-9a-f-]{36}):'),
    (select m.quota_id::text from bifurcate_metering.measurements m where m.id=measurement)),
  'service',(select 'app:'||q.model_id from bifurcate_metering.measurements m join bifurcate_metering.quotas q on q.id=m.quota_id where m.id=measurement));
 with rows as (select * from billing.book_rows(p_actor,p_scope,p_org) r where r.tx=p_tx),
 names as (select key,code,name from billing.book_chart(p_actor,p_scope,p_org))
 select jsonb_build_object(
  'transaction',jsonb_build_object('id',t.guid,'posted',t.post_date at time zone 'UTC','entered',t.enter_date at time zone 'UTC',
    'num',t.num,'kind',coalesce(ref.kind,'posting'),'sourceRef',ref.source_ref,'description',coalesce(ev->>'model',t.description)),
  'splits',coalesce((select jsonb_agg(jsonb_build_object('account',jsonb_build_object('id',r.key,'code',n.code,'name',n.name,'label',n.name),
    'unit',r.unit,'scale',r.scale,'debit',greatest(r.atoms,0)::text,'credit',greatest(-r.atoms,0)::text,'reconcile',r.reconcile,'visible',true)
    order by r.own desc,r.atoms desc) from rows r join names n on n.key=r.key),'[]')
   ||case when p_scope='distributor' then '[]'::jsonb else coalesce((
    select jsonb_agg(jsonb_build_object('account',jsonb_build_object('id',null,'code',null,'name',null,
      'label',case when sa.owner_kind='system' and sa.owner_ref='revenue' then '平台收入'
                   when sa.owner_kind='system' and sa.owner_ref like 'quota-escrow:%' then '其他参与方配额预留'
                   when sa.owner_kind='system' then '平台账户' else '其他参与方' end),
      'unit',sa.unit,'scale',u.minor_scale,
      'debit',greatest(billing.book_atoms(s.quantity_num,s.quantity_denom,u.minor_scale),0)::text,
      'credit',greatest(-billing.book_atoms(s.quantity_num,s.quantity_denom,u.minor_scale),0)::text,
      'reconcile',s.reconcile_state,'visible',false))
    from gnucash.splits s join billing.gnc_accounts g on g.account_guid=s.account_guid
    join billing.accounts sa on sa.id=g.billing_account_id join billing.credit_units u on u.unit=sa.unit
    where s.tx_guid=p_tx and s.guid not in (select r.split from rows r)),'[]') end,
  'evidence',ev,'links',links)
 into result;
 return result;
end $$;

-- Generic report table. income/balance/trial are computed here; cash and ledger come later and
-- are refused rather than returned empty.
create function payment_api.book_report(p_actor uuid,p_scope text,p_org text,p_kind text,
 p_start timestamptz,p_end timestamptz,p_pivot text)
returns jsonb language plpgsql stable security definer set search_path=pg_catalog,pg_temp as $$
declare result jsonb; pivot text:=coalesce(p_pivot,'account');
begin
 if p_actor is null then raise insufficient_privilege; end if;
 perform billing.book_period(p_start,p_end);
 if p_kind in ('cash','ledger') then raise exception 'report kind not available yet' using errcode='0A000'; end if;
 if p_kind not in ('income','balance','trial') or pivot not in ('account','service') then
  raise exception 'invalid report' using errcode='22023';
 end if;
 with rows as materialized (select * from billing.book_rows(p_actor,p_scope,p_org)),
 chart as (select * from billing.book_chart(p_actor,p_scope,p_org)),
 typed as (
  select r.*,c.type,c.code,c.name,
   case when pivot='service' then coalesce((select md.name||' '||md.revision from bifurcate_metering.measurements m
     join bifurcate_metering.quotas q on q.id=m.quota_id join bifurcate_metering.models md on md.id=q.model_id
     where m.id=substring(r.source_ref from '^measurement(?:-refund)?:([0-9a-f-]{36}):')::uuid),'未归属服务') end service
  from rows r join chart c on c.key=r.key
 ), lines as (
  -- one row per (unit, section, account or service)
  select t.unit,t.scale,
   case when t.type in ('INCOME') then 1 when t.type='EXPENSE' then 2
        when t.type in ('ASSET','BANK','CASH','RECEIVABLE') then 3 when t.type in ('LIABILITY','PAYABLE','CREDIT') then 4 else 5 end section,
   case when pivot='service' and p_kind='income' then 's:'||t.service else t.key end key,
   min(case when pivot='service' and p_kind='income' then null else t.code end) code,
   case when pivot='service' and p_kind='income' then min(t.name)||' · '||t.service else min(t.name) end name,
   sum(t.atoms) filter (where t.posted>=p_start and t.posted<p_end) period,
   sum(t.atoms) filter (where t.posted<p_end) closing
  from typed t group by t.unit,t.scale,3,4,t.service
 ), picked as (
  select l.*,case p_kind when 'income' then -coalesce(l.period,0) * case when l.section=2 then -1 else 1 end
                         else coalesce(l.closing,0) end amount
  from lines l
  where (p_kind='income' and l.section in (1,2)) or (p_kind in ('balance','trial'))
 ), retained as (
  select unit,scale,-sum(coalesce(closing,0)) amount from lines where section in (1,2) group by unit,scale
 ), table_rows as (
  select p.unit,p.scale,p.section,1 ord,jsonb_build_object('id',case when p.key like 's:%' then null else p.key end,'code',p.code,'name',p.name,'depth',1,'role','account','unit',p.unit,'scale',p.scale,
   'values',case p_kind when 'trial' then jsonb_build_object('debit',greatest(p.amount,0)::text,'credit',greatest(-p.amount,0)::text)
                 when 'balance' then jsonb_build_object('amount',(case when p.section=3 then p.amount else -p.amount end)::text)
                 else jsonb_build_object('amount',p.amount::text) end) j
  from picked p where p.amount<>0 and not (p_kind='balance' and p.section in (1,2))
  union all
  select r.unit,r.scale,5,1,jsonb_build_object('id',null,'code',null,'name','本期及以前累计净额','depth',1,'role','account','unit',r.unit,'scale',r.scale,
   'values',jsonb_build_object('amount',r.amount::text))
  from retained r where p_kind='balance' and r.amount<>0
 ), sections as (
  select x.unit,x.scale,x.section,
   jsonb_build_object('name',case x.section when 1 then '收入' when 2 then '费用' when 3 then '资产' when 4 then '负债' else '权益' end,
    'depth',0,'role','section','unit',x.unit,'scale',x.scale,'values',jsonb_build_object()) head,
   jsonb_agg(x.j order by x.j->>'code',x.j->>'name') body,
   jsonb_build_object('name',case x.section when 1 then '收入合计' when 2 then '费用合计' when 3 then '资产合计' when 4 then '负债合计' else '权益合计' end,
    'depth',0,'role','subtotal','unit',x.unit,'scale',x.scale,'values',
    case when p_kind='trial' then jsonb_build_object('debit',sum((x.j->'values'->>'debit')::numeric)::text,'credit',sum((x.j->'values'->>'credit')::numeric)::text)
    else jsonb_build_object('amount',sum((x.j->'values'->>'amount')::numeric)::text) end) foot
  from table_rows x group by x.unit,x.scale,x.section
 ), totals as (
  select s.unit,s.scale,
   case p_kind
    when 'income' then sum(case when s.section=1 then (s.foot->'values'->>'amount')::numeric else -(s.foot->'values'->>'amount')::numeric end)
    when 'balance' then sum(case when s.section=3 then (s.foot->'values'->>'amount')::numeric else -(s.foot->'values'->>'amount')::numeric end)
   end net,
   sum((s.foot->'values'->>'debit')::numeric) debit,sum((s.foot->'values'->>'credit')::numeric) credit
  from sections s group by s.unit,s.scale
 )
 select jsonb_build_object('kind',p_kind,'pivot',pivot,
  'scope',jsonb_build_object('kind',p_scope,'ref',case p_scope when 'personal' then p_actor::text when 'organization' then p_org end),
  'start',p_start,'end',p_end,
  'columns',case p_kind when 'trial' then '[{"key":"debit","label":"借方"},{"key":"credit","label":"贷方"}]'::jsonb
    when 'balance' then '[{"key":"amount","label":"期末"}]'::jsonb else '[{"key":"amount","label":"本期"}]'::jsonb end,
  'rows',coalesce((select jsonb_agg(r order by u,sec,ord) from (
    select s.unit u,s.section sec,0 ord,s.head r from sections s
    union all select s.unit,s.section,1,e from sections s,jsonb_array_elements(s.body) e
    union all select s.unit,s.section,2,s.foot from sections s
    union all select t.unit,9,3,jsonb_build_object('name',case p_kind when 'income' then '本期净额 · ' when 'balance' then '资产 − 负债 − 权益 · ' else '合计 · ' end||t.unit,
      'depth',0,'role','total','unit',t.unit,'scale',t.scale,'values',
      case when p_kind='trial' then jsonb_build_object('debit',t.debit::text,'credit',t.credit::text) else jsonb_build_object('amount',t.net::text) end)
    from totals t) z),'[]'),
  'checks',coalesce((select jsonb_agg(jsonb_build_object('label',
     case p_kind when 'trial' then '借贷相等 · '||t.unit when 'balance' then '资产 = 负债 + 权益 · '||t.unit else '收支来自已过账分录 · '||t.unit end,
     'ok',case p_kind when 'trial' then t.debit=t.credit when 'balance' then t.net=0 else true end)) from totals t),'[]'),
  'notes',jsonb_build_array('内部 Credit 未估值，不折算为现金；不同单位分别列示，不相加。'),
  'status',jsonb_build_object('estimate',false,'pending',0,'unpriced','[]'::jsonb,'gaps','[]'::jsonb),
  'next',null)
 into result;
 return result;
end $$;

revoke all on function billing.book_atoms(bigint,bigint,integer),billing.book_groups(),billing.book_derived(),
 billing.book_own(uuid,text,text),billing.book_rows(uuid,text,text),billing.book_chart(uuid,text,text),
 billing.book_period(timestamptz,timestamptz),
 payment_api.book_accounts(uuid,text,text,timestamptz,timestamptz),
 payment_api.book_register(uuid,text,text,text,timestamptz,timestamptz,jsonb,text,integer),
 payment_api.book_transaction(uuid,text,text,text),
 payment_api.book_report(uuid,text,text,text,timestamptz,timestamptz,text) from public;

-- Quota directory for a scope: quotas funded by a wallet in scope (consumer side) and quotas on a
-- model owned by a wallet in scope (provider side). Distributor sees every quota. Newest first.
create function payment_api.book_quotas(p_actor uuid,p_scope text,p_org text,p_filter jsonb,p_cursor text,p_limit integer)
returns jsonb language plpgsql stable security definer set search_path=pg_catalog,pg_temp as $$
declare q text:=nullif(trim(p_filter->>'q'),''); st text:=nullif(p_filter->>'state',''); side text:=nullif(p_filter->>'side','');
 lim integer:=coalesce(p_limit,50); c_at timestamptz; c_id uuid; result jsonb;
begin
 if p_actor is null then raise insufficient_privilege; end if;
 if lim<1 or lim>200 or length(coalesce(q,''))>100 or (p_filter is not null and jsonb_typeof(p_filter)<>'object')
    or st not in ('active','expired','closed') or side not in ('consumer','provider') then
  raise exception 'invalid quota request' using errcode='22023';
 end if;
 if p_cursor is not null then
  if p_cursor !~ '^[0-9]{1,20}/[0-9a-f-]{36}$' then raise exception 'invalid cursor' using errcode='22023'; end if;
  c_at:=to_timestamp(split_part(p_cursor,'/',1)::numeric/1000000); c_id:=split_part(p_cursor,'/',2)::uuid;
 end if;
 with wallets as materialized (
  select a.id from billing.accounts a
  where (p_scope='personal' and a.owner_kind='personal' and a.owner_ref=p_actor::text)
     or (p_scope='organization' and p_org is not null and a.owner_kind='organization' and a.owner_ref=p_org)
 ), visible as (
  select x.*,m.name model_name,m.revision,m.meter,m.measurement_unit,m.owner_account,a.unit,u.minor_scale,
   case when p_scope='distributor' then 'distributor'
        when x.consumer_account in (select id from wallets) then 'consumer' else 'provider' end side_,
   case when x.state='closed' then 'closed' when x.ends_at<=now() then 'expired' else 'active' end status
  from bifurcate_metering.quotas x join bifurcate_metering.models m on m.id=x.model_id
  join billing.accounts a on a.id=x.consumer_account join billing.credit_units u on u.unit=a.unit
  where p_scope='distributor' or x.consumer_account in (select id from wallets) or m.owner_account in (select id from wallets)
 ), hits as (
  select * from visible v
  where (st is null or v.status=st) and (side is null or v.side_=side)
   and (q is null or position(lower(q) in lower(v.resource_ref||' '||v.model_name||' '||v.revision||' '||v.meter))>0)
 ), page as (
  select * from hits h where p_cursor is null or (h.created_at,h.id)<(c_at,c_id)
  order by h.created_at desc,h.id desc limit lim+1
 )
 select jsonb_build_object(
  'count',(select count(*) from hits),
  'next',(select to_char(extract(epoch from p.created_at)*1000000,'FM99999999999999999999')||'/'||p.id
          from (select * from page order by created_at desc,id desc offset lim-1 limit 1) p
          where (select count(*) from page)>lim),
  'items',coalesce((select jsonb_agg(jsonb_build_object(
    'id',p.id,'side',p.side_,'status',p.status,'state',p.state,
    'account',case when p.side_ in ('consumer','distributor') then 'p:quota:'||p.id end,
    'model',jsonb_build_object('id',p.model_id,'name',p.model_name,'revision',p.revision,'meter',p.meter,
      'measurementUnit',p.measurement_unit,'ownerWallet',p.owner_account),
    'consumerWallet',p.consumer_account,'resourceRef',p.resource_ref,
    'capacity',p.capacity::text,'consumed',p.consumed::text,'available',(p.capacity-p.consumed)::text,
    'startsAt',p.starts_at,'endsAt',p.ends_at,'allowProvider',p.allow_provider,'feeBasisPoints',p.fee_basis_points,
    'budget',p.budget_atoms::text,'committed',p.committed_atoms::text,'settled',p.settled_atoms::text,
    'released',p.released_atoms::text,'held',(p.budget_atoms-p.settled_atoms-p.released_atoms)::text,
    'unit',p.unit,'scale',p.minor_scale,'createdAt',p.created_at)
    order by p.created_at desc,p.id desc) from (select * from page order by created_at desc,id desc limit lim) p),'[]'))
 into result;
 return result;
end $$;
revoke all on function payment_api.book_quotas(uuid,text,text,jsonb,text,integer) from public;

-- Identity sends [scope, organization, platform, ...] in params; the organization and platform flag
-- are resolved there from the live session. A participant scope never reaches the distributor book.
create function billing.book_scope(p_args jsonb,p_tenants text[]) returns text[]
language plpgsql immutable set search_path=pg_catalog,pg_temp as $$
declare kind text:=p_args->>0; org text:=nullif(p_args->>1,''); platform boolean:=coalesce((p_args->>2)::boolean,false);
begin
 if kind='personal' then return array['personal',null];
 elsif kind='organization' and org is not null and org=any(p_tenants) then return array['organization',org];
 elsif kind='distributor' and platform then return array['distributor',null];
 end if;
 raise insufficient_privilege using message='book scope denied';
end $$;
revoke all on function billing.book_scope(jsonb,text[]) from public;

-- Same dispatcher as 095 plus the book reads.
create or replace function native_ledger.dispatch() returns trigger language plpgsql
security definer set search_path=pg_catalog,pg_temp as $$
declare tenants text[]:=array[]::text[];
begin
 -- During an incremental update, old personal callers still send arrays.
 if jsonb_typeof(new.args)='object' then
  tenants:=array(select jsonb_array_elements_text(new.args->'scope'));
  new.args:=new.args->'params';
 end if;
 if new.actor is null or new.args is null then raise insufficient_privilege; end if;
 case new.op
 when 'my_wallets' then
 select coalesce(jsonb_agg(jsonb_build_object('wallet_id',a.id,'unit',a.unit,
  'minor_scale',u.minor_scale,'available_atoms',billing.gnc_balance(a.id)::text) order by a.unit),'[]')
 into new.result from billing.accounts a join billing.credit_units u on u.unit=a.unit
 where a.owner_kind='personal' and a.owner_ref=new.actor::text;
 when 'my_journal' then
 new.result:=payment_api.credit_journal_page(new.actor,tenants,(new.args->>0)::uuid,(new.args->>1)::text,(new.args->>2)::text);
 when 'bifurcate_model_register' then
 new.result:=payment_api.bifurcate_model_register(new.actor,tenants,(new.args->>0)::uuid,(new.args->>1)::text,(new.args->>2)::text,(new.args->>3)::text,(new.args->>4)::text,(new.args->>5)::numeric,(new.args->>6)::bigint,(new.args->>7)::boolean);
 when 'bifurcate_model_read' then
 new.result:=payment_api.bifurcate_model_read(new.actor,tenants,(new.args->>0)::uuid);
 when 'bifurcate_quota_create' then
 new.result:=payment_api.bifurcate_quota_create(new.actor,tenants,(new.args->>0)::uuid,(new.args->>1)::uuid,(new.args->>2)::text,(new.args->>3)::numeric,(new.args->>4)::timestamptz,(new.args->>5)::timestamptz,(new.args->>6)::boolean,(new.args->>7)::bigint,(new.args->>8)::text);
 when 'bifurcate_quota_read' then
 new.result:=payment_api.bifurcate_quota_read(new.actor,tenants,(new.args->>0)::uuid);
 when 'bifurcate_measurement_record' then
 new.result:=payment_api.bifurcate_measurement_record(new.actor,tenants,(new.args->>0)::uuid,(new.args->>1)::text,(new.args->>2)::numeric,(new.args->>3)::timestamptz,(new.args->>4)::timestamptz,(new.args->>5)::text);
 when 'bifurcate_measurement_settle' then
 new.result:=payment_api.bifurcate_measurement_settle(new.actor,tenants,(new.args->>0)::uuid);
 when 'bifurcate_measurement_refund' then
 new.result:=payment_api.bifurcate_measurement_refund(new.actor,tenants,(new.args->>0)::uuid,(new.args->>1)::bigint,(new.args->>2)::text);
 when 'bifurcate_quota_close' then
 new.result:=payment_api.bifurcate_quota_close(new.actor,tenants,(new.args->>0)::uuid);
 when 'bifurcate_quota_reconcile' then
 new.result:=payment_api.bifurcate_quota_reconcile(new.actor,tenants,(new.args->>0)::uuid);
 when 'billing_wallets' then
 new.result:=payment_api.billing_wallets(new.actor,tenants);
 when 'credit_wallet_ensure' then
 new.result:=payment_api.credit_wallet_ensure(new.actor,tenants,(new.args->>0)::text,(new.args->>1)::text,(new.args->>2)::text);
 when 'credit_wallet_read' then
 new.result:=payment_api.credit_wallet_read(new.actor,tenants,(new.args->>0)::uuid);
 when 'credit_reconcile' then
 new.result:=payment_api.credit_reconcile(new.actor,tenants,(new.args->>0)::uuid);
 when 'funds_pool_create' then
 new.result:=payment_api.funds_pool_create(new.actor,tenants,(new.args->>0)::uuid,(new.args->>1)::text);
 when 'funds_pool_read' then
 new.result:=payment_api.funds_pool_read(new.actor,tenants,(new.args->>0)::uuid);
 when 'funds_pool_deposit' then
 new.result:=payment_api.funds_pool_deposit(new.actor,tenants,(new.args->>0)::uuid,(new.args->>1)::uuid,(new.args->>2)::bigint,(new.args->>3)::text);
 when 'funds_pool_withdraw' then
 new.result:=payment_api.funds_pool_withdraw(new.actor,tenants,(new.args->>0)::uuid,(new.args->>1)::uuid,(new.args->>2)::bigint,(new.args->>3)::text);
 when 'credit_exchange_quote' then
 new.result:=payment_api.credit_exchange_quote(new.actor,tenants,(new.args->>0)::uuid,(new.args->>1)::text,(new.args->>2)::text,(new.args->>3)::bigint,(new.args->>4)::bigint,(new.args->>5)::timestamptz);
 when 'credit_exchange_execute' then
 new.result:=payment_api.credit_exchange_execute(new.actor,tenants,(new.args->>0)::uuid,(new.args->>1)::uuid,(new.args->>2)::uuid,(new.args->>3)::bigint,(new.args->>4)::text);
 when 'bifurcate_resource_quotas' then
 new.result:=payment_api.bifurcate_resource_quotas(tenants);
 when 'bifurcate_resource_usage' then
 declare lo timestamptz:=(new.args->>0)::timestamptz; hi timestamptz:=(new.args->>1)::timestamptz;
 begin
  if lo is null or hi is null or not isfinite(lo) or not isfinite(hi)
     or hi<=lo or hi-lo>interval '31 days' then
   raise exception 'invalid report period' using errcode='22023';
  end if;
  select jsonb_build_object('items',coalesce(jsonb_agg(to_jsonb(x) order by tenant_ref,resource_ref,meter),'[]'))
  into new.result from (
   select tenant_ref,resource_ref,meter,measurement_unit,
    sum(effective_quantity * extract(epoch from least(hi,effective_end)-greatest(lo,effective_start))
        /nullif(extract(epoch from effective_end-effective_start),0))::text quantity
   from bifurcate_metering.effective_occupancy
   where tenant_ref=any(tenants) and effective_start<hi and effective_end>lo and effective_end>effective_start
   group by tenant_ref,resource_ref,meter,measurement_unit
  ) x;
 end;
 when 'book_accounts' then
 declare sc text[]:=billing.book_scope(new.args,tenants);
 begin new.result:=payment_api.book_accounts(new.actor,sc[1],sc[2],(new.args->>3)::timestamptz,(new.args->>4)::timestamptz); end;
 when 'book_register' then
 declare sc text[]:=billing.book_scope(new.args,tenants);
 begin new.result:=payment_api.book_register(new.actor,sc[1],sc[2],new.args->>3,(new.args->>4)::timestamptz,(new.args->>5)::timestamptz,
  nullif(new.args->6,'null'::jsonb),new.args->>7,(new.args->>8)::integer); end;
 when 'book_transaction' then
 declare sc text[]:=billing.book_scope(new.args,tenants);
 begin new.result:=payment_api.book_transaction(new.actor,sc[1],sc[2],new.args->>3); end;
 when 'book_report' then
 declare sc text[]:=billing.book_scope(new.args,tenants);
 begin new.result:=payment_api.book_report(new.actor,sc[1],sc[2],new.args->>3,(new.args->>4)::timestamptz,(new.args->>5)::timestamptz,new.args->>6); end;
 when 'book_quotas' then
 declare sc text[]:=billing.book_scope(new.args,tenants);
 begin new.result:=payment_api.book_quotas(new.actor,sc[1],sc[2],nullif(new.args->3,'null'::jsonb),new.args->>4,(new.args->>5)::integer); end;
 else raise insufficient_privilege;
 end case;
 return new;
end$$;
commit;

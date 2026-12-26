-- Only include within the trusted serializable importer or reviewed bootstrap.
do $close$
declare
 payer uuid; provider uuid; r record; price numeric; cost numeric; due bigint;
 prior numeric; paid bigint; leg uuid; opening bigint; dest bigint;
begin
 perform pg_advisory_xact_lock(hashtextextended('biziops-gnucash-book',0));
 if current_database()<>'re8ch_billing' or current_user<>'re8ch_billing_owner'
   or current_setting('transaction_isolation')<>'serializable' or pg_is_in_recovery()
   or not exists(select from bifurcate_metering.occupancy_sources where source_ref='platform-bifurcate' and tenant_ref='re8ch')
 then raise exception 'wrong target'; end if;
 select id into strict payer from billing.accounts where owner_kind='organization' and owner_ref='re8ch' and unit='CREDITS';
 select id into strict provider from billing.accounts where owner_kind='organization' and owner_ref='admin' and unit='CREDITS';
 select coalesce(sum(exact_credits),0),coalesce(sum(atoms),0) into prior,paid from billing.root_cost_receipts;
 if round(prior)<>paid then raise exception 'prior rounding mismatch'; end if;
 for r in select d.starts,d.report,encode(sha256(convert_to(d.report::text,'UTF8')),'hex') digest
  from bifurcate_metering.service_cost_days d where d.source_ref='platform-bifurcate'
  order by d.starts for update loop
  if exists(select from billing.root_cost_receipts where starts=r.starts and digest=r.digest) then continue; end if;
  if not exists(select from pg_temp.approved_root where starts=r.starts and digest=r.digest)
   or r.starts+(r.report->>'hours')::int*interval '1 hour'>now()
   or r.report->>'basis'<>'contract-v1' or not (r.report ? 'pool')
   or exists(select from jsonb_each(r.report->'services') s,jsonb_each_text(s.value->'amounts') a
      where a.key not in ('5110','5120','5130','5160') or a.value is null or a.value::numeric<0)
   or abs((select sum(a.value::numeric) from jsonb_each(r.report->'services') s,jsonb_each_text(s.value->'amounts') a)
          -(r.report->>'pool')::numeric)>0.00000001
  then raise exception 'unverified cost day %',r.starts; end if;
  select sum(a.value::numeric) into cost from jsonb_each(r.report->'services') s,jsonb_each_text(s.value->'amounts') a
   where r.report->'owners'->>s.key='re8ch' and s.key like 'platform/%' and s.key<>'platform/application.ledger.v1';
  select 100*credits_numerator::numeric/minor_denominator into strict price from billing.purchase_rates
   where currency='CNY' and effective_at<=r.starts order by effective_at desc limit 1;
  if cost is null or cost<0 or cost>(r.report->>'pool')::numeric+0.00000001 or price<=0
   then raise exception 'invalid valuation'; end if;
  prior:=prior+cost*price;
  due:=round(prior)-paid;
  opening:=billing.gnc_balance(payer); dest:=billing.gnc_balance(provider); leg:=null;
  if due>opening then raise exception 'insufficient re8ch Credits'; end if;
  if due>0 then
   leg:=billing.gnc_post('settle','root-cost:platform-bifurcate:'||extract(epoch from r.starts)::bigint,payer,provider,due);
   if billing.gnc_transfer_valid(leg) is not true or billing.gnc_balance(payer) is distinct from opening-due
     or billing.gnc_balance(provider) is distinct from dest+due then raise exception 'unbalanced root transfer'; end if;
  end if;
  insert into billing.root_cost_receipts values(r.starts,r.digest,r.report->>'evidence',cost,price,cost*price,due,leg,now());
  paid:=paid+due;
 end loop;
 raise notice 'cumulative root Credits %',paid;
end $close$;

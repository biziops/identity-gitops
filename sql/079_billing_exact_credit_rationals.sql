-- Integer quotient/remainder avoids numeric division rounding before ceil/floor.
begin transaction isolation level serializable;

create or replace function payment_api.credit_exchange_execute(p_actor uuid,p_tenants text[],p_quote uuid,p_from_account uuid,p_to_account uuid,p_amount bigint,p_key text)
returns jsonb language plpgsql security definer set default_transaction_isolation='serializable' set search_path=billing,pg_catalog,pg_temp as $$
declare quote billing.credit_exchange_quotes; old billing.credit_exchanges; incoming uuid; outgoing uuid;
  amount_out bigint; debit uuid; credit uuid; result billing.credit_exchanges;
begin
  if not billing.can_use(p_from_account,p_actor,p_tenants) or not billing.can_use(p_to_account,p_actor,p_tenants) then
    raise exception 'wallet access denied' using errcode='42501'; end if;
  if p_amount is null or p_amount<=0 or p_key is null or length(p_key) not between 8 and 100 then raise exception 'invalid exchange' using errcode='22023'; end if;
  perform pg_advisory_xact_lock(hashtextextended('exchange:'||p_actor||':'||p_key,0));
  select * into old from billing.credit_exchanges where actor=p_actor and idempotency_key=p_key;
  if found then
    if old.quote_id<>p_quote or old.from_account<>p_from_account or old.to_account<>p_to_account or old.amount_in<>p_amount then
      raise exception 'exchange idempotency conflict' using errcode='23505'; end if;
    return to_jsonb(old);
  end if;
  select * into strict quote from billing.credit_exchange_quotes where id=p_quote;
  if quote.expires_at<=now() then raise exception 'exchange quote expired' using errcode='22023'; end if;
  if (select unit from billing.accounts where id=p_from_account)<>quote.from_unit or
     (select unit from billing.accounts where id=p_to_account)<>quote.to_unit then
    raise exception 'exchange unit mismatch' using errcode='22023'; end if;
  amount_out:=div(p_amount::numeric*quote.numerator,quote.denominator)::bigint;
  if amount_out<=0 then raise exception 'exchange rounds to zero' using errcode='22023'; end if;
  incoming:=billing.pool_account(quote.pool_id,quote.from_unit); outgoing:=billing.pool_account(quote.pool_id,quote.to_unit);
  debit:=billing.omni_post('adjustment','exchange:'||p_actor||':'||p_key||':in',p_from_account,incoming,p_amount);
  credit:=billing.omni_post('adjustment','exchange:'||p_actor||':'||p_key||':out',outgoing,p_to_account,amount_out);
  insert into billing.credit_exchanges(actor,idempotency_key,quote_id,from_account,to_account,amount_in,amount_out,debit_transfer,credit_transfer)
    values(p_actor,p_key,p_quote,p_from_account,p_to_account,p_amount,amount_out,debit,credit) returning * into result;
  return to_jsonb(result);
end $$;

create or replace function payment_api.bifurcate_measurement_record(p_actor uuid,p_tenants text[],p_quota uuid,p_event_id text,p_quantity numeric,
 p_start timestamptz,p_end timestamptz,p_evidence_sha256 text)
returns jsonb language plpgsql security definer set default_transaction_isolation='serializable' set search_path=bifurcate_metering,billing,pg_catalog,pg_temp as $$
declare q bifurcate_metering.quotas; model bifurcate_metering.models; old bifurcate_metering.measurements; charge bigint; fee bigint; source text;
begin
 select * into strict q from bifurcate_metering.quotas where id=p_quota for update;
 if not bifurcate_metering.quota_access(p_quota,p_actor,p_tenants) then raise exception 'measurement writer denied' using errcode='42501'; end if;
 if not bifurcate_metering.exact_quantity(p_quantity) or p_quantity<=0 or p_event_id is null or length(p_event_id) not between 1 and 100 or
    p_evidence_sha256 is null or p_evidence_sha256 !~ '^[0-9a-f]{64}$' or p_start is null or p_end is null or p_end<=p_start or
    p_start<q.starts_at or p_end>q.ends_at or p_end>now()+interval '5 minutes' then raise exception 'invalid measurement' using errcode='22023'; end if;
 select * into old from bifurcate_metering.measurements where quota_id=p_quota and event_id=p_event_id;
 if found then
   if old.quantity<>p_quantity or old.period_start<>p_start or old.period_end<>p_end or old.evidence_sha256<>p_evidence_sha256 then
     raise exception 'measurement idempotency conflict' using errcode='23505'; end if;
   return to_jsonb(old);
 end if;
 if q.state<>'active' or q.ends_at<=now() then raise exception 'quota closed or expired' using errcode='22023'; end if;
 select * into strict model from bifurcate_metering.models where id=q.model_id;
 if not model.active then raise exception 'model inactive' using errcode='22023'; end if;
 if q.consumed+p_quantity>q.capacity then raise exception 'quota capacity exceeded' using errcode='P0001'; end if;
 charge:=(div(p_quantity*model.price_atoms,model.bundle_quantity)+case when mod(p_quantity*model.price_atoms,model.bundle_quantity)>0 then 1 else 0 end)::bigint;
 if charge>q.budget_atoms-q.committed_atoms then raise exception 'quota Credit budget exceeded' using errcode='P0001'; end if;
 fee:=div(charge::numeric*q.fee_basis_points,10000)::bigint;
 source:=case when billing.can_use(q.consumer_account,p_actor,p_tenants) then 'consumer-reported' else 'provider-reported' end;
 insert into bifurcate_metering.measurements(quota_id,event_id,quantity,period_start,period_end,evidence_sha256,recorded_by,provenance,charge_atoms,provider_atoms,platform_atoms)
 values(p_quota,p_event_id,p_quantity,p_start,p_end,p_evidence_sha256,p_actor,source,charge,charge-fee,fee) returning * into old;
 update bifurcate_metering.quotas set consumed=consumed+p_quantity,committed_atoms=committed_atoms+charge where id=p_quota;
 return to_jsonb(old);
end $$;

create or replace function payment_api.bifurcate_measurement_refund(p_actor uuid,p_tenants text[],p_measurement uuid,p_amount bigint,p_key text)
returns jsonb language plpgsql security definer set default_transaction_isolation='serializable' set search_path=bifurcate_metering,billing,pg_catalog,pg_temp as $$
declare m bifurcate_metering.measurements; q bifurcate_metering.quotas; model bifurcate_metering.models; old bifurcate_metering.refunds; platform_delta bigint; provider_delta bigint; revenue uuid; v_unit text; pt uuid; ft uuid;
begin
 select * into strict m from bifurcate_metering.measurements where id=p_measurement;
 select * into strict q from bifurcate_metering.quotas where id=m.quota_id for update;
 select * into strict model from bifurcate_metering.models where id=q.model_id;
 if not bifurcate_metering.model_owner(model.id,p_actor,p_tenants) then raise exception 'only model provider may authorize a service refund' using errcode='42501'; end if;
 select * into strict m from bifurcate_metering.measurements where id=p_measurement for update;
 if p_amount is null or p_amount<=0 or p_key is null or length(p_key) not between 8 and 100 then raise exception 'invalid refund' using errcode='22023'; end if;
 select * into old from bifurcate_metering.refunds where measurement_id=p_measurement and request_key=p_key;
 if found then
   if old.amount_atoms<>p_amount then raise exception 'refund idempotency conflict' using errcode='23505'; end if;
   return to_jsonb(old);
 end if;
 if m.state<>'settled' or p_amount>m.charge_atoms-m.refunded_atoms then raise exception 'refund exceeds settled charge' using errcode='22023'; end if;
 platform_delta:=div((m.refunded_atoms::numeric+p_amount)*m.platform_atoms,m.charge_atoms)::bigint-m.refunded_platform_atoms;
 provider_delta:=p_amount-platform_delta;
 select a.unit into strict v_unit from billing.accounts a where id=q.consumer_account;
 select a.id into strict revenue from billing.accounts a where owner_kind='system' and owner_ref='revenue' and a.unit=v_unit;
 if provider_delta>0 then pt:=billing.omni_post('refund','measurement-refund:'||m.id||':'||p_key||':provider',model.owner_account,q.consumer_account,provider_delta); end if;
 if platform_delta>0 then ft:=billing.omni_post('refund','measurement-refund:'||m.id||':'||p_key||':platform',revenue,q.consumer_account,platform_delta); end if;
 insert into bifurcate_metering.refunds(measurement_id,request_key,amount_atoms,platform_atoms,provider_transfer,platform_transfer)
 values(m.id,p_key,p_amount,platform_delta,pt,ft) returning * into old;
 update bifurcate_metering.measurements set refunded_atoms=refunded_atoms+p_amount,refunded_platform_atoms=refunded_platform_atoms+platform_delta where id=m.id;
 -- A financial refund never erases physical consumption or restores quota.
 return to_jsonb(old);
end $$;
notify pgrst,'reload schema';
commit;

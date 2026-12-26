-- A lost HTTP response must not reserve the same wallet's Credits twice.
-- Apply after 055, before deploying the registry image that calls this RPC.
begin transaction isolation level serializable;

alter table billing.service_quotes add column idempotency_key text;
create unique index service_quotes_account_idempotency_key
  on billing.service_quotes(account_id,idempotency_key)
  where idempotency_key is not null;

create or replace function payment_api.billing_service_quote_reserve_idempotent(
  p_account uuid,p_actor uuid,p_tenants text[],p_service_ref text,
  p_scope_hash text,p_expires timestamptz,p_idempotency_key text)
returns jsonb language plpgsql security definer
set search_path=billing,pg_catalog,pg_temp as $$
declare v_existing billing.service_quotes; v_created jsonb;
begin
  if p_idempotency_key is null or length(trim(p_idempotency_key)) not between 8 and 100
    or p_idempotency_key<>trim(p_idempotency_key) then
    raise exception 'invalid quote idempotency key';
  end if;
  if not billing.can_use(p_account,p_actor,p_tenants) then
    raise exception 'wallet access denied';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(
    'billing-quote:'||p_account::text||':'||p_idempotency_key,0));
  select * into v_existing from billing.service_quotes
    where account_id=p_account and idempotency_key=p_idempotency_key;
  if found then
    if v_existing.service_ref is distinct from p_service_ref
      or v_existing.scope_hash is distinct from p_scope_hash
      or v_existing.expires_at is distinct from p_expires then
      raise sqlstate '23505' using message='quote idempotency conflict';
    end if;
    return to_jsonb(v_existing);
  end if;
  v_created:=payment_api.billing_service_quote_reserve(p_account,p_actor,p_tenants,
    p_service_ref,p_scope_hash,p_expires);
  update billing.service_quotes set idempotency_key=p_idempotency_key
    where id=(v_created->>'id')::uuid returning * into v_existing;
  return to_jsonb(v_existing);
end $$;

-- The old no-key RPC must not remain a publicly callable double-reserve path.
revoke execute on function payment_api.billing_service_quote_reserve_idempotent(
  uuid,uuid,text[],text,text,timestamptz,text) from public;
revoke execute on function payment_api.billing_service_quote_reserve(
  uuid,uuid,text[],text,text,timestamptz) from public,payment_app_rw;
grant execute on function payment_api.billing_service_quote_reserve_idempotent(
  uuid,uuid,text[],text,text,timestamptz,text) to payment_app_rw;
notify pgrst,'reload schema';
commit;

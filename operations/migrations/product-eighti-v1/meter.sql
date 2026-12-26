begin;
set local lock_timeout='3s';
set local statement_timeout='30s';
set local search_path=pg_catalog,pg_temp;
select pg_advisory_xact_lock(hashtextextended('biziops-billing-schema',0));

-- Run as the existing installer, never as the application or a superuser.
-- Require the same non-inherited administration edge as eighti-read-v1.
do $$begin
 if current_user<>'supabase_admin' or session_user<>current_user
    or current_database()<>'re8ch_billing' or pg_is_in_recovery()
    or pg_has_role('eighti_owner','SET') or pg_has_role('eighti_owner','USAGE')
    or has_schema_privilege('eighti_owner','payment','USAGE,CREATE')
    or has_schema_privilege(current_user,'eighti','USAGE')
    or not has_function_privilege(current_user,'bifurcate_api.eighti_read_grants()','EXECUTE')
    or not exists(select from payment.siren_schema_revisions where source='sql/143_product_wallet.sql'
       and sha256='50b9d45e49fb31ea4d9ce2b638a97ba609b45784a637ca349d862766a302a0dd')
    or (select count(*) from pg_class c join pg_namespace n on n.oid=c.relnamespace
        where n.nspname='eighti' and c.relname in ('operations','delegated_read_usage')
          and c.relowner='eighti_owner'::regrole and c.relkind='r')<>2
 then raise exception 'unexpected 8i metering installation authority'; end if;
end $$;

-- Empty on installation. A separate reviewed decision must pin the buyer's
-- exact binding and revision. Runtime roles cannot create or change a pin.
create table payment.product_eighti_sales (
 tenant text not null check(btrim(tenant)<>'' and tenant not in ('8iops','admin')),
 service_ref text not null references payment.product_plans(service_ref)
   check(service_ref in ('8iops/agent-runtime.v1','8iops/tool-catalog.v1')),
 binding_ref text not null check(btrim(binding_ref)<>''),
 revision_ref text not null check(btrim(revision_ref)<>''),
 primary key(tenant,service_ref)
);
revoke all on payment.product_eighti_sales from public,anon,authenticated,payment_app_ro,
 payment_app_rw,payment_pgrst,software_event_writer,software_contract_approver,eighti_runtime;

-- The installer cannot read the operations table. Only the operation owner
-- verifies the accepted receipt and returns a boolean, never the response.
grant eighti_owner to current_user with admin false, inherit false, set true granted by current_user;
grant create,usage on schema payment to eighti_owner;
set local role eighti_owner;
create function payment.product_receipt_matches(op text,buyer text,route text,observed timestamptz)
returns boolean language sql stable security definer set search_path=pg_catalog,pg_temp as $$
 select exists(select from eighti.operations o
   where o.operation_id=op and o.tenant=buyer and o.method='GET' and o.path=route
    and route in ('/v1/agents','/v1/catalog') and o.state='Completed' and o.status=200
    and o.response->>'operationId'=o.operation_id
    and o.response#>>'{result,organizationRef}'=buyer
    and o.finished_at is not null and isfinite(observed)
    and o.finished_at between observed-interval '5 minutes' and observed+interval '5 minutes')
$$;
revoke all on function payment.product_receipt_matches(text,text,text,timestamptz) from public;
grant execute on function payment.product_receipt_matches(text,text,text,timestamptz) to supabase_admin;
reset role;
revoke create on schema payment from eighti_owner;

-- Read only the installation authority's existing bindings. A wallet cannot
-- grant access to another organization or turn a provider pin into a buyer.
create function payment.product_read_binding(p_tenant text,p_service text)
returns table(binding_ref text,revision_ref text,route text)
language sql stable set search_path=pg_catalog,pg_temp as $$
 select g.binding_ref,g.revision_ref,m.route
 from bifurcate_api.eighti_read_grants() g
 join (values
  ('8iops/agent-runtime.v1','tool://8iops/agent-directory','agents.read','/v1/agents'),
  ('8iops/tool-catalog.v1','tool://8iops/tool-catalog','catalog.read','/v1/catalog')
 ) m(service,tool,scope,route) on m.service=p_service and m.tool=g.tool_ref and m.scope=g.scope
 where g.tenant=p_tenant and g.tenant not in ('8iops','admin','')
   and g.owner_org='8iops' and g.audience='https://eighti.service.re8ch.com'
   and btrim(g.binding_ref)<>'' and btrim(g.revision_ref)<>''
$$;
revoke all on function payment.product_read_binding(text,text) from public;

create or replace function payment.product_eighti_ready(p_tenant text,p_service_ref text)
returns boolean language sql stable set search_path=pg_catalog,pg_temp as $$
 select (select count(*)=1 from payment.product_read_binding(p_tenant,p_service_ref))
 and exists(select from payment.product_read_binding(p_tenant,p_service_ref) g
    join payment.product_eighti_sales x using(binding_ref,revision_ref)
    where x.tenant=p_tenant and x.service_ref=p_service_ref)
 and not exists(select from billing.subscriptions s where s.consumer_tenant_ref=p_tenant
    and s.service_ref=p_service_ref and s.status in ('active','suspended'))
$$;
revoke all on function payment.product_eighti_ready(text,text) from public;

-- The runtime inserts usage BEFORE marking the operation complete. Validate
-- both at commit. A rejected debit must roll back the successful response too.
-- Same key as tenant-mcp recordEightiRead. There is only one charge even
-- when its outbox projection subsequently arrives in the Credits pipeline.
create function payment.product_read_key(t text,s text,op text) returns text
language sql immutable strict set search_path=pg_catalog as $$
 select 'ue_'||left(encode(sha256(convert_to(t,'UTF8')||decode('00','hex')||
  convert_to(s,'UTF8')||decode('00','hex')||convert_to(op,'UTF8')),'hex'),32)
$$;
revoke all on function payment.product_read_key(text,text,text) from public;
create function payment.product_eighti_meter() returns trigger
language plpgsql security definer set search_path=pg_catalog,pg_temp as $$
begin
 if not exists(select from payment.product_wallets w join payment.product_plans p using(plan)
    where w.tenant=new.tenant and p.service_ref=new.service_ref) then return null; end if;
 if new.owner_org<>'8iops' or new.quantity<>1 or new.meter_code<>'successful_calls'
    or not payment.product_eighti_ready(new.tenant,new.service_ref)
    or not exists(
       select from payment.product_read_binding(new.tenant,new.service_ref) g
       where g.binding_ref=new.binding_ref and g.revision_ref=new.revision_ref
        and payment.product_receipt_matches(new.operation_id,new.tenant,g.route,new.observed_at)
    ) then raise exception 'invalid prepaid read receipt'; end if;
 if not payment.product_debit(new.tenant,new.service_ref,'eighti:'||payment.product_read_key(new.tenant,new.service_ref,new.operation_id),1,new.observed_at)
    then raise exception 'unsettled prepaid read'; end if;
 return null;
end $$;
revoke all on function payment.product_eighti_meter() from public;
-- Trigger creation checks EXECUTE at installation. No lasting grant of
-- access to the payment schema or any cross-owner role is required.
grant execute on function payment.product_eighti_meter() to eighti_owner;
set local role eighti_owner;
create constraint trigger product_eighti_meter after insert on eighti.delegated_read_usage
 deferrable initially deferred for each row execute function payment.product_eighti_meter();
reset role;
revoke execute on function payment.product_eighti_meter() from eighti_owner;
revoke usage on schema payment from eighti_owner;
revoke eighti_owner from current_user granted by current_user;

create function payment.product_eighti_projection() returns trigger
language plpgsql security definer set search_path=pg_catalog,pg_temp as $$
declare buyer text;
begin
 select owner_ref into buyer from billing.accounts where id=new.account_id
  and owner_kind='organization' and unit='CREDITS';
 -- Check the immutable debit first. The outbox rounds period timestamps,
 -- so a matching receipt must never fall back to a Credits charge.
 if not exists(select from payment.product_debits where event_id='eighti:'||new.event_id)
    and not exists(select from payment.product_wallets w join payment.product_plans p using(plan)
      where w.tenant=buyer and p.service_ref=new.service_ref and w.enrolled_at<=new.period_end)
 then return null; end if;
 if new.meter_code<>'successful_calls' or new.quantity<>1 or new.settled_at is not null
  or not exists(select from payment.product_debits d join payment.product_plans p using(plan)
    where d.event_id='eighti:'||new.event_id and d.tenant=buyer and p.service_ref=new.service_ref
     and d.quantity=1) then raise exception 'unmatched prepaid projection'; end if;
 update billing.usage_events set settled_at=clock_timestamp(),settlement_attempted_at=clock_timestamp()
  where event_id=new.event_id;
 return null;
end $$;
revoke all on function payment.product_eighti_projection() from public;
create trigger product_eighti_projection after insert on billing.usage_events
 for each row when (new.service_ref in ('8iops/agent-runtime.v1','8iops/tool-catalog.v1'))
 execute function payment.product_eighti_projection();
do $$begin
 if pg_has_role('eighti_owner','SET') or pg_has_role('eighti_owner','USAGE')
   or has_schema_privilege('eighti_owner','payment','USAGE,CREATE')
   or has_schema_privilege(current_user,'eighti','USAGE')
   or has_function_privilege('eighti_runtime','payment.product_receipt_matches(text,text,text,timestamptz)','EXECUTE')
   or has_function_privilege('payment_pgrst','payment.product_eighti_meter()','EXECUTE')
   or exists(select from payment.product_eighti_sales)
 then raise exception 'unexpected 8i metering privileges or activation'; end if;
end $$;
commit;

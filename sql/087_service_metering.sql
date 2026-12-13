begin;
-- Preserve signed raw observations. Earlier confirmed coverage wins on [start,end).
create view bifurcate_metering.effective_occupancy as
select r.*,period_start+overlap_seconds*interval '1 second' effective_start,
       period_end effective_end,
       quantity*(extract(epoch from period_end-period_start)-overlap_seconds)
         /extract(epoch from period_end-period_start) effective_quantity
from bifurcate_metering.occupancy_reconciliation r;
alter view bifurcate_metering.effective_occupancy owner to re8ch_billing_owner;

-- Privileged operator snapshots are rates, never wallet postings.
create table bifurcate_metering.node_cost_snapshots (
 source_ref text not null references bifurcate_metering.occupancy_sources,
 as_of timestamptz not null, report jsonb not null,
 primary key(source_ref,as_of),
 check (jsonb_typeof(report->'rows')='array' and report->>'basis'='hourly-run-rate'
        and to_timestamp((report->>'as_of')::bigint)=as_of)
);
alter table bifurcate_metering.node_cost_snapshots owner to re8ch_billing_owner;
revoke all on bifurcate_metering.node_cost_snapshots from public,dbrole_readonly,dbrole_offline,dbrole_admin,payment_app_ro,payment_app_rw;

-- A tariff revision is also the quota template. No subscription or escrow on publication.
create view bifurcate_metering.service_tariffs as
select id model_id,owner_account,name,revision,meter,measurement_unit,bundle_quantity,price_atoms,
       'app:'||id::text resource_ref,public,active
from bifurcate_metering.models where meter like 'app.%' or meter like 'catalog.%';
alter view bifurcate_metering.service_tariffs owner to re8ch_billing_owner;

create function bifurcate_metering.check_service_binding() returns trigger
language plpgsql security definer set search_path=pg_catalog,pg_temp as $$
declare m bifurcate_metering.models;
begin
 if tg_table_name='models' then m:=new;
 else
   select * into strict m from bifurcate_metering.models where id=new.model_id;
   if (m.meter like 'app.%' or m.meter like 'catalog.%') and
      new.resource_ref is distinct from 'app:'||m.id::text then
     raise exception 'tariff resource mismatch' using errcode='22023';
   end if;
 end if;
 if m.meter like 'catalog.%' and not exists(
    select from billing.services s join billing.accounts a on a.id=m.owner_account
    where s.service_ref=m.name and s.service_kind='software' and a.owner_kind='organization'
    and s.owner_tenant_ref=a.owner_ref and s.lifecycle='published'
    and s.pricing_mode in ('metered','fixed_and_metered')
 ) then raise exception 'published software owner required' using errcode='42501'; end if;
 return new;
end $$;
alter function bifurcate_metering.check_service_binding() owner to re8ch_billing_owner;
revoke all on function bifurcate_metering.check_service_binding() from public;
create trigger check_service_model before insert on bifurcate_metering.models
 for each row execute function bifurcate_metering.check_service_binding();
create trigger check_service_quota before insert on bifurcate_metering.quotas
 for each row execute function bifurcate_metering.check_service_binding();

create index service_quota_model on bifurcate_metering.quotas(model_id);
create or replace function payment_api.bifurcate_model_read(p_actor uuid,p_tenants text[],p_model uuid)
returns jsonb language plpgsql stable security definer set default_transaction_isolation='repeatable read'
set search_path=bifurcate_metering,billing,pg_catalog,pg_temp as $$
declare model bifurcate_metering.models; result jsonb; own boolean;
begin
 select * into strict model from bifurcate_metering.models where id=p_model;
 own:=bifurcate_metering.model_owner(p_model,p_actor,p_tenants);
 if not model.public and not own then raise exception 'model access denied' using errcode='42501'; end if;
 result:=to_jsonb(model)||jsonb_build_object('credit_unit',(select unit from billing.accounts where id=model.owner_account),'rounding','ceil-per-measurement');
 if model.meter like 'app.%' or model.meter like 'catalog.%' then
   result:=result||jsonb_build_object('quota_resource','app:'||model.id::text);
   if own then
     result:=result||jsonb_build_object('observations',(
       select jsonb_build_object('subscriptions',count(distinct q.id)::text,
         'measurements',count(m.id)::text,'quantity',coalesce(sum(m.quantity),0)::text,
         'settled_atoms',coalesce(sum(m.charge_atoms) filter(where m.state='settled'),0)::text,
         'refunded_atoms',coalesce(sum(m.refunded_atoms),0)::text,
         'provider_net_atoms',coalesce(sum(m.provider_atoms-m.refunded_atoms+m.refunded_platform_atoms)
            filter(where m.state='settled'),0)::text)
       from bifurcate_metering.quotas q left join bifurcate_metering.measurements m on m.quota_id=q.id
       where q.model_id=p_model));
   end if;
 end if;
 return result;
end $$;
revoke all on bifurcate_metering.effective_occupancy,bifurcate_metering.service_tariffs
 from public,dbrole_readonly,dbrole_offline,dbrole_admin,payment_app_ro,payment_app_rw;
notify pgrst,'reload schema';
commit;

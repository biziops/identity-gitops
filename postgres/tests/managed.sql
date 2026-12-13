-- Exercise the upgrade against the old organization and wallet RPC signatures.
create role service_role;
create role re8ch_billing_owner;
create role supabase_admin;
grant usage on schema billing,gnucash to re8ch_billing_owner;
grant select on all tables in schema billing,gnucash to re8ch_billing_owner;
grant execute on function billing.gnc_balance(uuid) to re8ch_billing_owner;
\ir ../../sql/083_billing_identity_wallet_projection.sql
\ir ../../sql/091_billing_native_positions.sql
create schema biziops_billing_projection;
create view biziops_billing_projection.wallet_positions as select * from billing.identity_wallet_positions;
alter table auth.users add column deleted_at timestamptz;
alter table core.organizations add column kind text default 'organization',add column personal_owner_id uuid,add column parent_ref text;
create table core.user_active_organizations(user_id uuid primary key,tenant_ref text,updated_at timestamptz);
create function core.can_access_tenant_resources(actor uuid,org text) returns boolean language sql as $$
 select exists(select from core.organization_members m join core.organizations o using(tenant_ref)
 where m.user_id=actor and m.tenant_ref=org and o.status='active' and m.status='active' and actor=api.current_user_id())
$$;
\ir ../../sql/092_identity_native_reads.sql
insert into core.organizations(tenant_ref,identity_ref,display_name,kind,personal_owner_id)
select 'home','home','Home','personal',id from auth.users;
insert into core.organization_members(user_id,tenant_ref,role) select id,'home','owner' from auth.users;
insert into billing.accounts(owner_kind,owner_ref,unit) values('organization','a','CREDITS'),('organization','b','CREDITS');
set request.jwt.claims='{"sub":"00000000-0000-4000-8000-000000000001","session_id":"10000000-0000-4000-8000-000000000001"}';
set role authenticated;
do $$begin
 if (select tenant_ref from api.my_tenant_runtime_contexts() where is_active) is distinct from 'home' then raise exception 'no personal';end if;
end$$;
reset role;
update core.user_active_organizations set tenant_ref='a';
begin read only;
set local role authenticated;
do $$begin
 if (select tenant_ref from api.my_tenant_runtime_contexts() where is_active) is distinct from 'a' then raise exception 'selection lost';end if;
 if (select array_agg(x->>'ownerRef' order by x->>'ownerRef') from jsonb_array_elements(api.credits_wallets()->'wallets') x)
 is distinct from array['00000000-0000-4000-8000-000000000001','a'] then raise exception 'wallet leak';end if;
end$$;
commit;
update core.organization_members set status='suspended';
set role authenticated;
do $$begin
 if exists(select from api.my_tenant_runtime_contexts()) or jsonb_array_length(api.credits_wallets()->'wallets')<>1 then raise exception 'suspended';end if;
end$$;
reset role;

begin;
-- Only a trusted upstream writer can insert a frozen sandbox obligation.
-- No customer-facing procedure can create, reprice or change its provider.
create table payment.software_sandbox_bills (
 id uuid primary key,
 tenant text not null,
 payer text not null,
 merchant text not null,
 revision text not null,
 provider text not null check(provider in ('stripe','paypal')),
 mode text not null check(mode in ('subscription','usage','milestone','one_off')),
 amount_minor integer not null check(amount_minor between 0 and 99999999),
 plan text not null default '',
 period text not null default '',
 closeout text not null default '',
 expires_at timestamptz not null,
 started_at timestamptz,
 provider_id text,
 approval_url text,
 check((provider_id is null)=(approval_url is null)),
 check(case when mode='subscription' then amount_minor=0 and plan<>'' else amount_minor>0 and plan='' end),
 check(case when mode='usage' then closeout<>'' and period<>'' else closeout='' and period='' end),
 unique(merchant,provider,provider_id)
);
create unique index software_sandbox_usage_once on payment.software_sandbox_bills(tenant,payer,closeout) where mode='usage';
revoke all on payment.software_sandbox_bills from public,payment_pgrst,payment_app_rw,payment_app_ro;

create function payment_api.software_sandbox_reserve(p_tenant text,p_payer text,p_id uuid,p_merchant text,p_provider text)
returns jsonb language plpgsql security definer set search_path=pg_catalog as $$
declare b payment.software_sandbox_bills;
begin
 update payment.software_sandbox_bills set started_at=coalesce(started_at,now())
 where id=p_id and tenant=p_tenant and payer=p_payer and merchant=p_merchant and provider=p_provider
 and expires_at>now() and (started_at is null or started_at>now()-interval '10 minutes')
 returning * into b;
 if not found then return '{}'::jsonb; end if;
 return jsonb_build_object('id',b.id,'tenant',b.tenant,'payer',b.payer,'merchant',b.merchant,'revision',b.revision,
 'provider',b.provider,'mode',b.mode,'amount_minor',b.amount_minor::text,'plan',b.plan,'period',b.period,
 'closeout',b.closeout,'provider_id',b.provider_id,'approval_url',b.approval_url);
end $$;

create function payment_api.software_sandbox_save(p_tenant text,p_payer text,p_id uuid,p_merchant text,p_provider text,
 p_revision text,p_provider_id text,p_approval_url text)
returns jsonb language plpgsql security definer set search_path=pg_catalog as $$
begin
 update payment.software_sandbox_bills set provider_id=p_provider_id,approval_url=p_approval_url
 where id=p_id and tenant=p_tenant and payer=p_payer and merchant=p_merchant and provider=p_provider
 and revision=p_revision and expires_at>now() and started_at>now()-interval '10 minutes'
 and p_provider_id<>'' and p_approval_url<>'' and
 (provider_id is null or (provider_id=p_provider_id and approval_url=p_approval_url));
 return jsonb_build_object('saved',found);
end $$;
revoke all on function payment_api.software_sandbox_reserve(text,text,uuid,text,text),
 payment_api.software_sandbox_save(text,text,uuid,text,text,text,text,text) from public,payment_app_ro;
grant execute on function payment_api.software_sandbox_reserve(text,text,uuid,text,text),
 payment_api.software_sandbox_save(text,text,uuid,text,text,text,text,text) to payment_app_rw;
commit;

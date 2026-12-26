create role billing_runtime_owner nologin;
grant usage on schema payment_api,billing to billing_runtime_owner;
grant select on table billing.omni_transfer_refs to supabase_admin;
alter function payment_api.billing_wallet_history(uuid,uuid,text[],integer)
  owner to billing_runtime_owner;
revoke select on table billing.omni_transfer_refs from billing_runtime_owner;

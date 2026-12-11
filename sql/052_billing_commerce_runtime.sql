-- Apply only to re8ch_billing. The legacy commerce_runtime role is managed by
-- another owner and is not granted to this database's PostgREST login roles.
begin;

create role billing_commerce_runtime nologin;
grant usage on schema commerce_api to billing_commerce_runtime;
grant execute on all functions in schema commerce_api to billing_commerce_runtime;
grant billing_commerce_runtime to commerce_authenticator, commerce_ro_authenticator;
grant connect on database re8ch_billing to commerce_authenticator,
  commerce_ro_authenticator, payment_pgrst;

commit;

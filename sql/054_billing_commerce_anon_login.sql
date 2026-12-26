-- Apply only to re8ch_billing after 053_billing_commerce_pgrst_login.sql.
-- PostgREST switches to this role for unauthenticated requests, including the
-- readiness probe. It does not receive Commerce RPC execution privileges.
begin;

grant commerce_anon to re8ch_commerce_pgrst with inherit false, set true;

commit;

-- Apply only to re8ch_billing after 052_billing_commerce_runtime.sql.
-- Reuse the existing managed Commerce PostgREST login credential while the
-- application targets this new database. The login receives RPC access only.
begin;

grant billing_commerce_runtime to re8ch_commerce_pgrst;
grant connect on database re8ch_billing to re8ch_commerce_pgrst;

commit;

-- The billing PostgREST login must be able to assume the narrowly scoped
-- payment_app_rw role for API-owned billing writes.
grant payment_app_rw to billing_supabase_pgrst_rw;

-- The history RPC runs as supabase_admin while the OmniLedger transfer table
-- is owned by the billing migration role. Grant only the read it needs.
grant select on billing.omni_transfer_refs to supabase_admin;

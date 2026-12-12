-- Read-only PostgREST uses a hot standby. Mutating RPCs remain Serializable;
-- read RPCs use the strongest snapshot isolation supported by recovery.
begin;
alter function payment_api.credit_wallet_read(uuid,text[],uuid) set default_transaction_isolation='repeatable read';
alter function payment_api.credit_reconcile(uuid,text[],uuid) set default_transaction_isolation='repeatable read';
alter function payment_api.bifurcate_model_read(uuid,text[],uuid) set default_transaction_isolation='repeatable read';
alter function payment_api.bifurcate_quota_read(uuid,text[],uuid) set default_transaction_isolation='repeatable read';
alter function payment_api.bifurcate_quota_reconcile(uuid,text[],uuid) set default_transaction_isolation='repeatable read';
alter function payment_api.bifurcate_resource_quotas(text[]) set default_transaction_isolation='repeatable read';
notify pgrst,'reload schema';
commit;

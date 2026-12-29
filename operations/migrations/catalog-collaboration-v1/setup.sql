-- Disposable database fixture matching the tenant-runtime collaboration columns.
set role re8ch_billing_migrator;
create schema tenant_runtime;
create table tenant_runtime.collaboration_connections(
 ref text primary key,tenant text,subject text,workload_subject text,scopes text,
 state text,expires bigint,provider_credential_ref text);
reset role;

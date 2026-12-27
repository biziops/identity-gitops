-- Supplier-only. Use the reviewed installation and delegation receipts.
\set ON_ERROR_STOP on
\set VERBOSITY terse
begin isolation level serializable;
set local lock_timeout='3s';
set local statement_timeout='15s';
set local role re8ch_catalog_migrator;
do $$
begin
  if current_database()<>'re8ch_billing' then
    raise exception 'wrong supplier database';
  end if;
end $$;
\ir guard.sql
select pg_temp.prebind_merchant(:'slot', :'server_id', :'ready_binding',
                                :'resolver_ref', :'image_digest', :'revision_digest') as created;
commit;

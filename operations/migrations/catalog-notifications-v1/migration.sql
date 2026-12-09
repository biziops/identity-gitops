-- One-time refresh infrastructure; tool publication continues to change rows only.
begin;
set local role re8ch_billing_migrator;

create or replace function bifurcate.notify_mcp_catalog_change()
returns trigger language plpgsql security definer
set search_path = pg_catalog, pg_temp
as $$
declare
  v_server text;
  v_audience text;
begin
  if TG_OP = 'DELETE' then v_server := OLD.server_ref;
  else v_server := NEW.server_ref;
  end if;
  -- A removed audience is no longer visible to the query below.
  if TG_TABLE_NAME = 'mcp_revision_audiences' then
    if TG_OP <> 'INSERT' then
      perform pg_notify('re8ch_mcp_catalog', encode(sha256(convert_to(OLD.audience_org_ref::text, 'UTF8')), 'hex'));
    end if;
    if TG_OP <> 'DELETE' then
      perform pg_notify('re8ch_mcp_catalog', encode(sha256(convert_to(NEW.audience_org_ref::text, 'UTF8')), 'hex'));
    end if;
  end if;
  for v_audience in
    select distinct audience_org_ref::text from bifurcate.mcp_revision_audiences
    where server_ref = v_server
  loop
    -- Commit notification is an invalidation hint, never an authorization grant.
    perform pg_notify('re8ch_mcp_catalog', encode(sha256(convert_to(v_audience, 'UTF8')), 'hex'));
  end loop;
  return null;
end;
$$;
revoke all on function bifurcate.notify_mcp_catalog_change() from public;

drop trigger if exists mcp_active_revision_notify on bifurcate.mcp_active_revisions;
create trigger mcp_active_revision_notify after insert or update or delete
on bifurcate.mcp_active_revisions for each row execute function bifurcate.notify_mcp_catalog_change();

do $$
declare v_table text;
begin
  foreach v_table in array array['mcp_catalog_registrations','mcp_revision_audiences',
    'mcp_servers','mcp_tools','mcp_server_revisions','mcp_revision_tools']
  loop
    execute format('drop trigger if exists mcp_catalog_notify on bifurcate.%I', v_table);
    execute format('create trigger mcp_catalog_notify after insert or update or delete on bifurcate.%I for each row execute function bifurcate.notify_mcp_catalog_change()', v_table);
  end loop;
end;
$$;
commit;

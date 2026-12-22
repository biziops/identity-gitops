-- Install once per database as the event trigger owner. No schema is enrolled by default.
begin;
create schema live_sql;
revoke all on schema live_sql from public;

create table live_sql.enrolled (
  namespace oid primary key,
  schema_name name not null unique check (schema_name !~ '^(pg_|information_schema$|live_sql$)')
);
create table live_sql.history (
  revision bigint generated always as identity primary key,
  changed_at timestamptz not null default clock_timestamp(),
  changed_by name not null default session_user,
  kind text not null,
  object_key text not null,
  action text not null,
  version text,
  definition text
);
create index on live_sql.history (object_key, revision desc);
create table live_sql.function_head (
  signature text primary key,
  version text not null,
  digest bytea not null
);
revoke all on all tables in schema live_sql from public;

create function live_sql.capture() returns event_trigger
language plpgsql security definer set search_path = pg_catalog as $$
declare
  obj record;
  source text;
  stamp text;
  body text;
  fingerprint bytea;
  previous live_sql.function_head%rowtype;
  changed boolean := false;
begin
  for obj in
    select distinct d.classid, d.objid, d.object_type, d.object_identity, d.command_tag
    from pg_event_trigger_ddl_commands() d
    join pg_namespace n on n.nspname = d.schema_name
    join live_sql.enrolled e on e.namespace = n.oid and e.schema_name = n.nspname
    where not d.in_extension
  loop
    stamp := null;
    body := null;
    if obj.classid = 'pg_proc'::regclass and obj.command_tag in ('CREATE FUNCTION','CREATE PROCEDURE') then
      select p.prosrc, pg_get_functiondef(p.oid) into strict source, body
      from pg_proc p where p.oid = obj.objid and p.prokind in ('f','p');
      stamp := substring(source from '^[[:space:]]*--[[:blank:]]*version:[[:blank:]]*([0-9]{8}T[0-9]{4}([0-9]{2})?)[[:blank:]]*($|[\r\n])');
      if length(stamp) = 13 then stamp := stamp || '00'; end if;
      fingerprint := sha256(convert_to(body,'UTF8'));
      -- Serialize first enrollment as well as concurrent replacements.
      perform pg_advisory_xact_lock(hashtextextended(obj.object_identity, 0));
      select * into previous from live_sql.function_head where signature = obj.object_identity for update;
      if found then
        if stamp is null or stamp < previous.version or
           (stamp = previous.version and fingerprint <> previous.digest) then
          raise exception 'stale or missing function version for %', obj.object_identity;
        end if;
      end if;
      if stamp is not null then
        insert into live_sql.function_head values(obj.object_identity,stamp,fingerprint)
        on conflict(signature) do update set version=excluded.version,digest=excluded.digest;
      end if;
    end if;
    insert into live_sql.history(kind,object_key,action,version,definition)
      values(obj.object_type,obj.object_identity,obj.command_tag,stamp,body);
    changed := true;
  end loop;
  if changed then perform pg_notify('pgrst','reload schema'); end if;
end $$;

create function live_sql.capture_drop() returns event_trigger
language plpgsql security definer set search_path = pg_catalog as $$
begin
  insert into live_sql.history(kind,object_key,action)
    select d.object_type,d.object_identity,'DROP'
    from pg_event_trigger_dropped_objects() d
    join pg_namespace n on n.nspname=d.schema_name
    join live_sql.enrolled e on e.namespace=n.oid and e.schema_name=n.nspname
    where d.original and not d.is_temporary;
  if found then perform pg_notify('pgrst','reload schema'); end if;
end $$;
revoke all on all functions in schema live_sql from public;
create event trigger biziops_sql_change on ddl_command_end execute function live_sql.capture();
create event trigger biziops_sql_drop on sql_drop execute function live_sql.capture_drop();
commit;

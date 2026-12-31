-- Install once in the shared registry. Provision the PostgREST role separately.
begin;
create schema identity_registry;
revoke all on schema identity_registry from public,anon,authenticated;
create table identity_registry.subjects (
  issuer text not null check (issuer like 'https://%' and length(issuer)<=512),
  subject text not null check (length(subject) between 1 and 255),
  global_id uuid not null,
  linked_at timestamptz not null default now(),
  primary key (issuer,subject),
  unique (global_id,issuer)
);
alter table identity_registry.subjects enable row level security;
revoke all on identity_registry.subjects from public,anon,authenticated,biziops_linker;

create function identity_registry.resolve_identity(provider text, account text)
returns uuid language sql stable security definer set search_path=pg_catalog,pg_temp as $$
 select global_id from identity_registry.subjects where issuer=provider and subject=account
$$;

create function identity_registry.link_identity(
 first_issuer text, first_subject text, second_issuer text, second_subject text
) returns uuid language plpgsql security definer set search_path=pg_catalog,pg_temp as $$
declare
 result uuid := gen_random_uuid();
 existing uuid;
begin
 if first_issuer=second_issuer then raise exception 'distinct issuers required'; end if;
 begin
  -- A newly verified provider can join an existing primary identity.
  -- Never merge two groups or replace a subject for the same issuer.
  existing := identity_registry.resolve_identity(first_issuer,first_subject);
  if existing is not null then
    insert into identity_registry.subjects(issuer,subject,global_id)
      values(second_issuer,second_subject,existing);
    return existing;
  end if;
  insert into identity_registry.subjects(issuer,subject,global_id)
  select i,s,result from (values(first_issuer,first_subject),(second_issuer,second_subject)) v(i,s)
  order by i,s;
 exception when unique_violation then
  -- Both inserts roll back together. Only an exact retry may reuse an ID.
  existing := identity_registry.resolve_identity(first_issuer,first_subject);
  if existing is null or existing is distinct from identity_registry.resolve_identity(second_issuer,second_subject)
  then return null; end if;
  return existing;
 end;
 return result;
end $$;
revoke all on all functions in schema identity_registry from public,anon,authenticated;
grant usage on schema identity_registry to biziops_linker;
grant execute on all functions in schema identity_registry to biziops_linker;
notify pgrst,'reload schema';
commit;

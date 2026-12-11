-- Platform subjects are bound to GoTrue UUIDs only after a verified platform
-- code and an explicit account choice. Never infer a link from email or phone.
begin;

create table if not exists core.platform_identities (
  provider text not null,
  issuer text not null,
  subject_hash text not null,
  user_id uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (provider, issuer, subject_hash),
  check (provider in ('wechat', 'alipay', 'douyin', 'tiktok', 'facebook', 'instagram', 'whatsapp')),
  check (subject_hash ~ '^[a-f0-9]{64}$')
);
create index if not exists platform_identities_user on core.platform_identities(user_id);

create table if not exists core.platform_auth_tickets (
  ticket_hash text primary key check (ticket_hash ~ '^[a-f0-9]{64}$'),
  provider text not null,
  issuer text not null,
  subject_hash text not null,
  expires_at timestamptz not null,
  consumed_at timestamptz,
  created_at timestamptz not null default now()
);
create index if not exists platform_auth_tickets_expiry on core.platform_auth_tickets(expires_at);

create or replace function api.platform_identity_begin(
  p_provider text, p_issuer text, p_subject_hash text, p_ticket_hash text
) returns uuid language plpgsql security definer
set search_path = pg_catalog, pg_temp as $$
declare v_user uuid;
begin
  if p_provider not in ('wechat', 'alipay', 'douyin', 'tiktok', 'facebook', 'instagram', 'whatsapp')
     or p_issuer = '' or p_subject_hash !~ '^[a-f0-9]{64}$'
     or p_ticket_hash !~ '^[a-f0-9]{64}$' then
    raise exception 'invalid platform identity';
  end if;
  select user_id into v_user from core.platform_identities
    where provider=p_provider and issuer=p_issuer and subject_hash=p_subject_hash;
  if v_user is null then
    insert into core.platform_auth_tickets(ticket_hash,provider,issuer,subject_hash,expires_at)
      values(p_ticket_hash,p_provider,p_issuer,p_subject_hash,now()+interval '5 minutes');
  end if;
  return v_user;
end $$;

create or replace function api.platform_identity_complete(p_ticket_hash text, p_user_id uuid)
returns uuid language plpgsql security definer
set search_path = pg_catalog, pg_temp as $$
declare v_ticket core.platform_auth_tickets%rowtype; v_existing uuid;
begin
  update core.platform_auth_tickets set consumed_at=now()
    where ticket_hash=p_ticket_hash and consumed_at is null and expires_at>now()
    returning * into v_ticket;
  if not found then raise exception 'ticket expired or already used'; end if;
  if not exists(select 1 from auth.users where id=p_user_id and deleted_at is null) then
    raise exception 'target user unavailable';
  end if;
  select user_id into v_existing from core.platform_identities
    where provider=v_ticket.provider and issuer=v_ticket.issuer and subject_hash=v_ticket.subject_hash
    for update;
  if v_existing is not null and v_existing <> p_user_id then
    raise exception 'platform identity already linked';
  end if;
  insert into core.platform_identities(provider,issuer,subject_hash,user_id)
    values(v_ticket.provider,v_ticket.issuer,v_ticket.subject_hash,p_user_id)
    on conflict do nothing;
  select user_id into v_existing from core.platform_identities
    where provider=v_ticket.provider and issuer=v_ticket.issuer and subject_hash=v_ticket.subject_hash;
  if v_existing <> p_user_id then raise exception 'platform identity already linked'; end if;
  insert into audit.identity_events(actor_id,event_type,subject_id,details)
    values(p_user_id,'platform_identity_linked',p_user_id,jsonb_build_object('provider',v_ticket.provider));
  return p_user_id;
end $$;

create or replace function api.platform_identity_ticket_valid(p_ticket_hash text)
returns boolean language sql stable security definer
set search_path = pg_catalog, pg_temp as $$
  select exists(select 1 from core.platform_auth_tickets
    where ticket_hash=p_ticket_hash and consumed_at is null and expires_at>now())
$$;

create or replace function api.my_platform_identities()
returns table(provider text, issuer text, created_at timestamptz)
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select p.provider,p.issuer,p.created_at from core.platform_identities p
  where p.user_id=api.current_user_id() order by p.created_at
$$;

revoke all on core.platform_identities, core.platform_auth_tickets from public, anon, authenticated;
revoke all on function api.platform_identity_begin(text,text,text,text),
  api.platform_identity_complete(text,uuid), api.platform_identity_ticket_valid(text),
  api.my_platform_identities() from public, anon;
grant execute on function api.platform_identity_begin(text,text,text,text),
  api.platform_identity_complete(text,uuid), api.platform_identity_ticket_valid(text) to identity_service;
grant execute on function api.my_platform_identities() to authenticated;
alter table core.platform_identities owner to supabase_admin;
alter table core.platform_auth_tickets owner to supabase_admin;
alter function api.platform_identity_begin(text,text,text,text) owner to supabase_admin;
alter function api.platform_identity_complete(text,uuid) owner to supabase_admin;
alter function api.platform_identity_ticket_valid(text) owner to supabase_admin;
alter function api.my_platform_identities() owner to supabase_admin;
commit;

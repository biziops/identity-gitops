create schema auth;
create table auth.users(id uuid primary key);
create table auth.identities(id uuid primary key);
-- Adapt modern PostgREST claims to the legacy setting consumed by migration 025.
create function public.legacy_sub() returns void language sql as $$
 select set_config('request.jwt.claim.sub',current_setting('request.jwt.claims')::jsonb->>'sub',true)
$$;

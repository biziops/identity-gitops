-- Standalone fixture: run only in an empty disposable database.
create role anon;
create role authenticated;
create role supabase_auth_admin;
create schema auth;
create table auth.oauth_clients (id uuid primary key);
\ir ../050_identity_cimd_audience.sql
insert into auth.oauth_clients values ('dd6ca58a-c418-4075-989d-940c1840a598');
insert into auth.cimd_client_bindings(client_id,metadata_url,resource) values
 ('dd6ca58a-c418-4075-989d-940c1840a598','https://claude.example/oauth/metadata','https://tools.example/mcp');
do $$
declare
 c jsonb := '{"sub":"user","aud":"authenticated","client_id":"dd6ca58a-c418-4075-989d-940c1840a598","role":"authenticated","app_metadata":{"groups":["member"]}}';
 result jsonb;
begin
 result := auth.cimd_access_token_hook(jsonb_build_object('claims',c))->'claims';
 if result->>'aud' <> 'https://tools.example/mcp' or result-'aud' <> c-'aud' then
  raise exception 'CIMD hook changed identity claims or failed to bind resource';
 end if;
 c := c-'client_id';
 if auth.cimd_access_token_hook(jsonb_build_object('claims',c))->'claims' <> c then
  raise exception 'non-CIMD login changed';
 end if;
 if has_table_privilege('authenticated','auth.cimd_client_bindings','SELECT') or
    has_table_privilege('anon','auth.cimd_client_bindings','INSERT') or
    has_function_privilege('authenticated','auth.cimd_access_token_hook(jsonb)','EXECUTE') then
  raise exception 'browser role can access internal CIMD state';
 end if;
end$$;
set role supabase_auth_admin;
select auth.cimd_access_token_hook('{"claims":{"aud":"authenticated","client_id":"dd6ca58a-c418-4075-989d-940c1840a598"}}');
reset role;

-- Signed installation metadata. This is a provider scope ceiling only.
-- The invocation issuer still requires separate active subject consent.
begin;
set local role re8ch_billing_migrator;
set local lock_timeout='5s';
set local statement_timeout='30s';
create table if not exists bifurcate.installed_tool_revisions (
 active_org_ref text not null check(active_org_ref ~ '^[a-z0-9][a-z0-9_-]{0,127}$' and active_org_ref<>'admin'),
 tool_ref text not null,
 owner_org_ref text not null check(owner_org_ref ~ '^[a-z0-9][a-z0-9_-]{0,127}$'),
 provider_kind text not null check(provider_kind ~ '^[a-z][a-z0-9_-]{0,63}$'),
 provider_audience text not null check(provider_audience ~ '^https://[a-z0-9.-]+/[a-zA-Z0-9._/-]+$'),
 allowed_scopes jsonb not null check(jsonb_typeof(allowed_scopes)='array' and jsonb_array_length(allowed_scopes) between 1 and 16),
 revision_ref text not null check(revision_ref ~ '^sha256:[0-9a-f]{64}$'),
 valid_from timestamptz not null default transaction_timestamp(),
 valid_until timestamptz not null default 'infinity',
 revoked_at timestamptz,
 primary key(active_org_ref,tool_ref,revision_ref),
 check(valid_from < valid_until),
 check(tool_ref ~ ('^tool://'||owner_org_ref||'/[a-z][a-z0-9-]{1,63}$'))
);
revoke all on bifurcate.installed_tool_revisions from public,billing_commerce_runtime;
create unique index if not exists one_installed_provider
 on bifurcate.installed_tool_revisions(active_org_ref,tool_ref) where revoked_at is null;

-- A native publication always owns its namespace, including after revocation.
-- A previous registration can never silently fall back to the installation.
create or replace view bifurcate.installed_tool_bindings as
 select i.active_org_ref,i.tool_ref,i.owner_org_ref,i.provider_kind,i.provider_audience,
        i.allowed_scopes,i.revision_ref
 from bifurcate.installed_tool_revisions i
 where i.revoked_at is null and i.valid_from <= statement_timestamp()
 and i.valid_until > statement_timestamp()
 and not exists(select from bifurcate.tool_revisions r where r.definition->>'toolRef'=i.tool_ref)
 and not exists(select from jsonb_array_elements(i.allowed_scopes) as s
   where jsonb_typeof(s)<>'string' or s#>>'{}' !~ '^[a-z][a-z0-9:._/-]{0,127}$');
revoke all on bifurcate.installed_tool_bindings from public,billing_commerce_runtime;
grant select on bifurcate.installed_tool_bindings to re8ch_billing_migrator;

-- GitOps supplier 8iops/agent-gitops 9118412009a58fbcd89382c12e6319965ba4b377
-- operations/catalog-directory/installed.json, exact four operations.
-- Replaying this revision never renews or un-revokes it.
insert into bifurcate.installed_tool_revisions
 (active_org_ref,tool_ref,owner_org_ref,provider_kind,provider_audience,allowed_scopes,revision_ref)
 values('re8ch','tool://8iops/stalwart-agent-tools','8iops','stalwart',
 'https://tools.service.re8ch.com/stalwart/mcp',
 '["contacts.read","contacts.write","calendar.read","calendar.subscribe"]',
 'sha256:29541039ed2ddaab7b64099cb6ea757284711e6064b837e05bddb44b921c40ba')
 on conflict (active_org_ref,tool_ref,revision_ref) do nothing;
select count(*) as eligible_provider_revisions from bifurcate.installed_tool_bindings
 where active_org_ref='re8ch' and tool_ref='tool://8iops/stalwart-agent-tools';
commit;

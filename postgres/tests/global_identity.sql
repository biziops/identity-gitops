create role biziops_linker;
set role installer;
\ir ../global_identity.sql
reset role;
set role biziops_linker;
do $$declare gid uuid; begin
 assert not has_schema_privilege('authenticated','identity_registry','usage');
 assert not has_table_privilege(current_user,'identity_registry.subjects','select');
 gid := identity_registry.link_identity('https://one','A','https://two','B');
 assert gid is not null and gid=identity_registry.resolve_identity('https://two','B');
 assert gid=identity_registry.link_identity('https://one','A','https://three','F');
 assert gid=identity_registry.resolve_identity('https://three','F');
 assert identity_registry.link_identity('https://one','A','https://three','G') is null;
 assert gid=identity_registry.link_identity('https://two','B','https://one','A');
 assert identity_registry.link_identity('https://one','C','https://two','B') is null;
 assert identity_registry.resolve_identity('https://one','C') is null;
 assert identity_registry.link_identity('https://one','A','https://two','C') is null;
 assert identity_registry.link_identity('https://one','B','https://two','A')<>gid;
end$$;
reset role;

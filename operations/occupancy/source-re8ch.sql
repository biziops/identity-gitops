begin;
insert into bifurcate_metering.occupancy_sources(source_ref,tenant_ref)
values ('platform-bifurcate','re8ch') on conflict do nothing;
do $$ begin
 if not exists(select from bifurcate_metering.occupancy_sources
    where source_ref='platform-bifurcate' and tenant_ref='re8ch')
 then raise exception 'collector source already bound elsewhere'; end if;
end $$;
commit;

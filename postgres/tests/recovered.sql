do $$begin
 if (select count(*) from billing.gnc_transfer_refs)<>5 or exists(select 1 from billing.gnc_transfer_refs where not billing.gnc_transfer_valid(transfer_id)) then raise exception 'invalid restore'; end if;
 if (select count(*) from bifurcate_metering.measurements)<>1 then raise exception 'duplicate usage'; end if;
end$$;

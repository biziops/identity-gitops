select id as wallet from billing.accounts where owner_ref='00000000-0000-4000-8000-000000000001' \gset
set role authenticated;
set request.jwt.claims='{"sub":"00000000-0000-4000-8000-000000000001","session_id":"10000000-0000-4000-8000-000000000001"}';
do $$begin
 if (select array_agg(available_atoms) from api.my_wallets()) is distinct from array['85'] then raise exception 'wallet isolation';end if;
 if (select api.my_journal(wallet_id)->>'count' from api.my_wallets()) is distinct from '4' then raise exception 'journal';end if;
end$$;
set request.jwt.claims='{"sub":"00000000-0000-4000-8000-000000000002","session_id":"10000000-0000-4000-8000-000000000002"}';
select set_config('test.foreign_wallet', :'wallet', false) is not null;
do $$begin
 begin
 perform api.my_journal(current_setting('test.foreign_wallet')::uuid);
 raise exception 'foreign wallet';
 exception when insufficient_privilege then null;
 end;
end$$;
reset role;

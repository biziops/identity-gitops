do $$
declare
  buyer uuid := '@buyer@';
  seller uuid := '@seller@';
  funded uuid;
  merchant uuid;
  issuer uuid;
begin
  if buyer=seller or exists(select from biziops_hot_ledger.runs where finished is null)
     or exists(select from billing.accounts where unit='HOTCHECK' and billing.gnc_balance(id)<>0)
     or not exists(select from billing.platform_fee_versions where effective_at<=now())
     then raise exception 'assurance book unavailable'; end if;
  select id into strict issuer from billing.accounts
    where owner_kind='system' and owner_ref='issuance' and unit='HOTCHECK';
  -- The two internal wallets cannot be created through ordinary registration.
  insert into billing.accounts(owner_kind,owner_ref,unit)
    values ('personal',buyer::text,'HOTCHECK') returning id into funded;
  insert into billing.accounts(owner_kind,owner_ref,unit)
    values ('personal',seller::text,'HOTCHECK') returning id into merchant;
  insert into biziops_hot_ledger.runs(consumer,provider) values(funded,merchant);
  perform billing.gnc_post('adjustment','hotcheck:'||funded||':fund',issuer,funded,10000);
  if billing.gnc_balance(funded)<>10000 or billing.gnc_balance(merchant)<>0
      or billing.gnc_balance(issuer)<>-10000 then raise exception 'assurance funding mismatch'; end if;
end $$;
select json_build_object('consumer',consumer,'provider',provider,'unit','HOTCHECK')
from biziops_hot_ledger.runs where finished is null;

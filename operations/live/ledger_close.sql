-- Durable recovery never trusts a caller-provided counterparty or amount.
do $$
declare
  run biziops_hot_ledger.runs;
  buyer uuid;
  seller uuid;
  issuer uuid;
  q bifurcate_metering.quotas;
  m bifurcate_metering.measurements;
  repair boolean := false;
begin
  select * into strict run from biziops_hot_ledger.runs
    where consumer='@consumer@' and provider='@provider@' for update;
  if run.finished is not null then return; end if;
  select owner_ref::uuid into strict buyer from billing.accounts
    where id=run.consumer and owner_kind='personal' and unit='HOTCHECK';
  select owner_ref::uuid into strict seller from billing.accounts
    where id=run.provider and owner_kind='personal' and unit='HOTCHECK';
  select id into strict issuer from billing.accounts
    where owner_kind='system' and owner_ref='issuance' and unit='HOTCHECK';

  -- Resolve partial executions using the same native operations as the API.
  for q in select * from bifurcate_metering.quotas where consumer_account=run.consumer for update loop
    if q.actor<>buyer or not exists(select from bifurcate_metering.models where id=q.model_id and owner_account=run.provider)
       or not exists(select from billing.accounts where id=q.escrow_account and unit='HOTCHECK'
                     and owner_kind='system' and owner_ref='quota-escrow:'||q.id)
       then raise exception 'unexpected assurance counterparty'; end if;
    for m in select * from bifurcate_metering.measurements where quota_id=q.id for update loop
      if m.state='recorded' then
        perform payment_api.bifurcate_measurement_settle(buyer,'{}',m.id);
        repair:=true;
      end if;
      if m.refunded_atoms<m.charge_atoms then
        perform payment_api.bifurcate_measurement_refund(seller,'{}',m.id,
          m.charge_atoms-m.refunded_atoms,'hotcheck-recovery:'||m.id);
        repair:=true;
      end if;
    end loop;
    if q.state='active' then
      perform payment_api.bifurcate_quota_close(buyer,'{}',q.id);
      repair:=true;
    end if;
    if (payment_api.bifurcate_quota_reconcile(buyer,'{}',q.id)->>'balanced')::boolean is not true
      or exists(select from bifurcate_metering.measurements where quota_id=q.id
                and (state<>'settled' or refunded_atoms<>charge_atoms))
      then raise exception 'unbalanced assurance quota'; end if;
  end loop;
  update bifurcate_metering.models set active=false, public=false where owner_account=run.provider;

  if billing.gnc_balance(run.consumer)<>10000 or billing.gnc_balance(issuer)<>-10000
    then raise exception 'unresolved assurance position'; end if;
  perform billing.gnc_post('adjustment','hotcheck:'||run.consumer||':retire',run.consumer,issuer,10000);
  if exists(select from billing.accounts where unit='HOTCHECK' and billing.gnc_balance(id)<>0)
    or (payment_api.credit_reconcile(buyer,'{}',run.consumer)->>'balanced')::boolean is not true
    or (payment_api.credit_reconcile(seller,'{}',run.provider)->>'balanced')::boolean is not true
    or exists (
      select from billing.gnc_transfer_refs r
      join billing.accounts a on a.id=r.debit_billing_account_id
      join billing.accounts b on b.id=r.credit_billing_account_id
      where 'HOTCHECK' in(a.unit,b.unit) and r.created_at>=run.started
        and (a.unit<>b.unit or not billing.gnc_transfer_valid(r.transfer_id))
    ) then raise exception 'unbalanced assurance ledger'; end if;
  update biziops_hot_ledger.runs set finished=now(),compensated=repair where consumer=run.consumer;
end $$;
select json_build_object('zero',true,'balanced',true,'compensated',compensated)
from biziops_hot_ledger.runs where consumer='@consumer@' and finished is not null;

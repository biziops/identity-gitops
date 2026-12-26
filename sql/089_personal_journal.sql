begin;
-- Keyset on native UTC posting time and transaction GUID, constrained to the same register.
create function payment_api.credit_journal_page(p_actor uuid,p_tenants text[],p_wallet uuid,p_section text,p_before text)
returns jsonb language plpgsql stable security definer set search_path=pg_catalog,pg_temp as $$
declare result jsonb; decimals integer;
begin
 select u.minor_scale into decimals from billing.accounts a join billing.credit_units u using(unit)
 where a.id=p_wallet and a.owner_kind='personal' and a.owner_ref=p_actor::text;
 if not found then raise exception 'personal account required' using errcode='42501'; end if;
 if p_section not in ('available','reserved') or p_before is null or
    (p_before<>'start' and p_before!~'^[a-f0-9]{32}$') then raise exception 'invalid page' using errcode='22023';end if;
 with ledgers as (
 select p_wallet id where p_section='available'
 union all select q.escrow_account from bifurcate_metering.quotas q
 where p_section='reserved' and q.consumer_account=p_wallet
 ), entries as materialized (
 select t.guid,t.post_date posted,coalesce(r.kind,'posting') kind,
 -sum(s.quantity_num::numeric*(power(10,decimals)::bigint/s.quantity_denom)) delta
 from ledgers a join billing.gnc_accounts g on g.billing_account_id=a.id
 join gnucash.splits s on s.account_guid=g.account_guid
 join gnucash.transactions t on t.guid=s.tx_guid
 left join billing.gnc_transfer_refs r on r.transaction_guid=t.guid
 group by t.guid,t.post_date,r.kind
 ), page as (
 select *,sum(delta) over(order by posted,guid rows unbounded preceding) running
 from entries where p_before='start' or (posted,guid)<(select posted,guid from entries where guid=p_before)
 order by posted desc,guid desc limit 21
 ), shown as (select * from page order by posted desc,guid desc limit 20)
 select jsonb_build_object('items',coalesce((select jsonb_agg(jsonb_build_object(
 'transaction',guid,'posted',posted at time zone 'UTC','kind',kind,'delta',delta::text,'balance',running::text)
 order by posted desc,guid desc) from shown),'[]'),
 'next',case when (select count(*) from page)>20 then (select guid from shown order by posted,guid limit 1) end,
 'count',(select count(*)::text from entries)) into result;
 return result;
end $$;
alter function payment_api.credit_journal_page(uuid,text[],uuid,text,text) owner to re8ch_billing_owner;
revoke all on function payment_api.credit_journal_page(uuid,text[],uuid,text,text) from public,anon,authenticated,service_role,payment_app_rw;
grant execute on function payment_api.credit_journal_page(uuid,text[],uuid,text,text) to payment_app_ro;
notify pgrst,'reload schema';
commit;

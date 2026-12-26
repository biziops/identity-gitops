do $test$
declare rows jsonb; org text;
begin
 foreach org in array array['admin','re8ch','8iops','nonmember-flow-check'] loop
  rows:=payment_api.billing_wallets(gen_random_uuid(),array[org])->'rootCosts';
  if org in ('admin','re8ch') then
   if jsonb_array_length(rows) is distinct from 30 or
      (select round(sum((line->>'exact_credits')::numeric)) from jsonb_array_elements(rows) line) is distinct from 8057
   then raise exception 'unexpected management amounts'; end if;
  elsif rows is distinct from '[]'::jsonb then raise exception 'unscoped costs'; end if;
 end loop;
end $test$;

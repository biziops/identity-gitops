#!/usr/bin/env bash
# Run once per closed quota with separate operator-managed libpq services.
# Re-run for a revocation to expire the local record. Provider link revocation
# is a separate operation; never treat this sandbox copy as live charge authority.
set -euo pipefail
: "${BILLING_SANDBOX_SERVICE:?}" "${PAYMENT_SANDBOX_SERVICE:?}"
[[ "$BILLING_SANDBOX_SERVICE" != "$PAYMENT_SANDBOX_SERVICE" ]]
[[ ${1-} =~ ^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$ ]]
row=$(PGSERVICE="$BILLING_SANDBOX_SERVICE" psql -XAtq -v ON_ERROR_STOP=1 -v quota="$1" <<'SQL'
select replace(encode(convert_to(to_jsonb(e)::text,'UTF8'),'base64'),chr(10),'')
from bifurcate_metering.siren_sandbox_export e where quota_id=:'quota'::uuid;
SQL
)
[[ "$row" =~ ^[A-Za-z0-9+/=]+$ ]] || { echo 'No collectible statement' >&2;exit 1; }
# Carry a single base64 JSON row over stdin, never in argv or an intermediate file.
{
 printf '%s\n' "\set payload $row"
 cat <<'SQL'
begin;
create temp table receipt on commit drop as
select * from jsonb_to_record(convert_from(decode(:'payload','base64'),'UTF8')::jsonb)
as r(id uuid,tenant text,payer text,merchant text,revision text,provider text,mode text,
 amount_minor integer,period text,closeout text,expires_at timestamptz,revoked_at timestamptz);
do $$
begin
 insert into payment.software_sandbox_bills as b
 (id,tenant,payer,merchant,revision,provider,mode,amount_minor,period,closeout,expires_at)
 select id,tenant,payer,merchant,revision,provider,mode,amount_minor,period,closeout,least(expires_at,revoked_at)
 from pg_temp.receipt
 on conflict(id) do update set expires_at=least(b.expires_at,excluded.expires_at)
 where (b.tenant,b.payer,b.merchant,b.revision,b.provider,b.mode,b.amount_minor,b.period,b.closeout)
 = (excluded.tenant,excluded.payer,excluded.merchant,excluded.revision,excluded.provider,excluded.mode,
    excluded.amount_minor,excluded.period,excluded.closeout);
 if not found then raise exception 'immutable sandbox obligation mismatch'; end if;
end $$;
commit;
SQL
} | PGSERVICE="$PAYMENT_SANDBOX_SERVICE" psql -Xq -v ON_ERROR_STOP=1

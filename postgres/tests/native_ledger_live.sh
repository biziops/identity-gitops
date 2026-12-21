#!/usr/bin/env bash
# Live PostgREST over the disposable split fixture that check.sh leaves running
# (biziops/identity-gitops#517). Run from check.sh with NATIVE_LEDGER_LIVE=1.
# Needs PGRST_BIN (PostgREST 14.12 static binary) and Schemathesis 4.29.1.
# NATIVE_LEDGER_LIVE=dump prints one response per read operation instead.
set -euo pipefail
cd "$(dirname "$0")/.."
: "${PGRST_BIN:?PostgREST binary required}"
st="${SCHEMATHESIS_BIN:-$(command -v schemathesis || true)}"
sql(){ psql -Xq -v ON_ERROR_STOP=1 "$@"; }
sql -d native_identity <<'SQL'
create role authenticator login noinherit;
grant anon,authenticated to authenticator;
SQL
secret=$(python3 -c 'import secrets;print(secrets.token_urlsafe(48))')
jwt(){ python3 - "$secret" "$1" "$2" <<'PY'
import base64,hashlib,hmac,json,sys,time
def b(x): return base64.urlsafe_b64encode(x).rstrip(b'=').decode()
secret,sub,sid=sys.argv[1:]
h=b(json.dumps({'alg':'HS256','typ':'JWT'}).encode())
p=b(json.dumps({'sub':sub,'session_id':sid,'role':'authenticated','aud':'authenticated','exp':int(time.time())+3600}).encode())
print(h+'.'+p+'.'+b(hmac.new(secret.encode(),(h+'.'+p).encode(),hashlib.sha256).digest()))
PY
}
member=$(jwt 00000000-0000-4000-8000-000000000001 10000000-0000-4000-8000-000000000001)
operator=$(jwt 00000000-0000-4000-8000-000000000002 10000000-0000-4000-8000-000000000002)
port=$(python3 -c 'import socket;s=socket.socket();s.bind(("127.0.0.1",0));print(s.getsockname()[1])')
log=$(mktemp)
PGRST_DB_URI="postgresql:///native_identity?host=$PGHOST&port=$PGPORT&user=authenticator" \
PGRST_DB_SCHEMAS=api PGRST_DB_ANON_ROLE=anon PGRST_JWT_SECRET="$secret" PGRST_JWT_AUD=authenticated \
PGRST_SERVER_HOST=127.0.0.1 PGRST_SERVER_PORT="$port" PGRST_DB_POOL=4 PGRST_LOG_LEVEL=warn \
 "$PGRST_BIN" >"$log" 2>&1 &
pid=$!
trap 'kill $pid 2>/dev/null || true' EXIT
base="http://127.0.0.1:$port"
for _ in $(seq 50); do curl -fsS -o /dev/null "$base/" 2>/dev/null && break; sleep 0.2; done
curl -fsS -o /dev/null "$base/" || { cat "$log"; exit 1; }
if [ "${NATIVE_LEDGER_LIVE}" = dump ]; then
 lo=$(date -u -d '-2 days' +%FT%TZ); hi=$(date -u -d '+1 day' +%FT%TZ)
 python3 - "$base" "$member" "$operator" "$lo" "$hi" <<'PY'
import json,sys,urllib.request
base,member,operator,lo,hi=sys.argv[1:]
def call(op,body,tok=member):
    r=urllib.request.Request(base+'/rpc/'+op,data=json.dumps(body).encode(),method='POST',headers={'Authorization':'Bearer '+tok,'Content-Type':'application/json'})
    try:
        with urllib.request.urlopen(r) as f: out=json.load(f)
    except urllib.error.HTTPError as e: out={'status':e.code,'body':json.loads(e.read() or b'null')}
    print('\n==',op,json.dumps(body)); print(json.dumps(out,ensure_ascii=False)[:1500]); return out
ws=call('my_wallets',{})
bw=call('billing_wallets',{})
wid=(ws[0].get('wallet_id') or ws[0].get('id')) if isinstance(ws,list) and ws else None
call('my_journal',{'wallet_id':wid})
call('credit_wallet_read',{'p_wallet':wid}); call('credit_reconcile',{'p_wallet':wid})
call('bifurcate_resource_quotas',{}); call('bifurcate_resource_usage',{'p_start':lo,'p_end':hi})
q=call('book_quotas',{'p_scope':'personal'})
qid=q['items'][0]['id'] if isinstance(q,dict) and q.get('items') else None
call('bifurcate_quota_read',{'p_quota':qid}); call('bifurcate_quota_reconcile',{'p_quota':qid})
if isinstance(q,dict) and q.get('items'): call('bifurcate_model_read',{'p_model':q['items'][0]['model']['id']})
call('book_accounts',{'p_scope':'personal','p_start':lo,'p_end':hi})
r=call('book_register',{'p_scope':'personal','p_limit':2})
call('book_report',{'p_scope':'personal','p_kind':'trial','p_start':lo,'p_end':hi})
if isinstance(r,dict) and r.get('items'): call('book_transaction',{'p_scope':'personal','p_transaction':r['items'][0]['tx']})
call('funds_pool_read',{'p_pool':'00000000-0000-4000-8000-0000000000aa'})
PY
 exit 0
fi
[ -n "$st" ] || { echo 'Install schemathesis==4.29.1'; exit 1; }
skip=$(python3 -c 'import json,sys;d=json.load(open(sys.argv[1]));print("|".join(o["post"]["operationId"] for o in d["paths"].values() if not o["post"]["x-native-ledger"]["liveFixture"]))' ../openapi/native-ledger.json)
ids=$(psql -XAtq -d postgres -c "select json_build_object('quota',(select id from bifurcate_metering.quotas order by created_at limit 1),'model',(select id from bifurcate_metering.models order by created_at limit 1),'measurement',(select id from bifurcate_metering.measurements order by created_at limit 1),'wallet',(select id from billing.accounts where owner_kind='personal' and owner_ref='00000000-0000-4000-8000-000000000001' limit 1))")
NATIVE_LEDGER_IDS="$ids" SCHEMATHESIS_HOOKS=native_ledger_hooks PYTHONPATH="$PWD/../tests" \
"$st" run ../openapi/native-ledger.json --url "$base/rpc" \
 --header "Authorization: Bearer $member" --checks all --exclude-checks unsupported_method,positive_data_acceptance --phases examples,coverage,fuzzing \
 --exclude-operation-id-regex "^($skip)\$" \
 --max-examples "${NATIVE_LEDGER_EXAMPLES:-30}" --no-shrink --workers 1 --max-failures "${NATIVE_LEDGER_MAX_FAILURES:-1}" --seed 517
echo native ledger live contract ok

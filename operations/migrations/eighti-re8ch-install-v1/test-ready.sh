#!/usr/bin/env bash
set -euo pipefail
if [[ $0 != /* ]]; then exec bash "$PWD/$0" "$@"; fi
cd "$(dirname "$0")/../../.."
# shellcheck source=/dev/null
source operations/migrations/eighti-re8ch-install-v1/test.sh
: "${subject:?local fixture missing}"
: "${dir:?missing fixture directory}"
python3 "$dir/test_ready.py"
# Only the isolated transaction is tested here. Do not generate an audit
# receipt or a rollout record. Reuse the original pending test objects.
sql <<'SQL'
update bifurcate.tool_bindings b set service_binding_ref=source.service_binding_ref,
 state='pending',ready_at=null from bifurcate.tool_installations i
 join bifurcate.ready_tool_bindings source using(publication_ref,revision_ref)
 where b.installation_ref=i.installation_ref and b.owner_org_ref='re8ch' and source.active_org_ref='8iops';
update bifurcate.tool_installations set state='pending',installed_at=null where installed_org_ref='re8ch';
SQL
check 0
python3 - "$dir" "$PGHOST" <<'PY'
import sys
from pathlib import Path
sys.path.insert(0,sys.argv[1])
from release import prerequisites
identity, facts = prerequisites('ready')
script = (Path(sys.argv[1])/'ready.sql').read_text().replace('@identity@',identity).replace('@facts@',facts)
for mode, observed, finish in [('expired','0','commit'),('preview','extract(epoch from now())','rollback'),
                               ('local','extract(epoch from now())','commit')]:
    (Path(sys.argv[2])/(mode+'.sql')).write_text(
        script.replace('@observed@',observed).replace('@receipt@','LOCAL_ONLY').replace('@finish@',finish+';'))
PY
promote() { sql -U supabase_admin -v subject_sha256="$subject" -f "$PGHOST/$1.sql"; }
deny promote expired
sql -c "update billing.entitlements set status='revoked' where service_ref='8iops/tool-catalog.v1'"
deny promote local
sql -c "update billing.entitlements set status='active'"
sql -c "update bifurcate.tool_bindings set state='failed' where binding_ref='toolbind_fd25a6809000bfe232debf434f9a7653'"
deny promote local
sql -c "update bifurcate.tool_bindings set state='pending' where owner_org_ref='re8ch' and state='failed'"
test "$(sql -Atc "select count(*) from bifurcate.tool_installations where installed_org_ref='re8ch' and state='pending'")" = 2
promote preview
check 0
promote local
check 2
deny promote local
contracts > "$PGHOST/after"
cmp "$PGHOST/before" "$PGHOST/after"
echo 'Ready transaction rollback, fail-closed checks and projection readback passed'

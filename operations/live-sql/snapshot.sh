#!/usr/bin/env bash
set -euo pipefail
umask 077
: "${PGDATABASE:?set the database name}"
[[ $PGDATABASE =~ ^[a-z_][a-z0-9_]*$ && $# == 1 ]]
root=$(git -C "$1" rev-parse --show-toplevel)
[[ $(git -C "$root" config --local --get liveSql.private) == true ]]
export PGOPTIONS="-c default_transaction_read_only=on"
schemas=$(psql -XAtq -v ON_ERROR_STOP=1 -c 'select e.schema_name from live_sql.enrolled e join pg_namespace n on n.oid=e.namespace and n.nspname=e.schema_name order by 1')
args=()
while read -r schema; do
  [[ $schema =~ ^[a-z_][a-z0-9_]*$ ]] || exit 1
  args+=("--schema=$schema")
done <<< "$schemas"
tmp=$(mktemp "$root/.snapshot.XXXXXXXX")
trap 'rm -f "$tmp"' EXIT
# Store review text only. Strip random psql envelope lines for stable diffs.
pg_dump --schema-only --strict-names --no-owner --no-privileges "${args[@]}" |
  sed -E '/^\\(un)?restrict [a-zA-Z0-9]+$/d' > "$tmp"
mv "$tmp" "$root/$PGDATABASE.sql.txt"
git -C "$root" add -- "$PGDATABASE.sql.txt"

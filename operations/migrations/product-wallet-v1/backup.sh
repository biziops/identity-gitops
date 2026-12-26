#!/bin/sh
# Run on the verified primary under the backup operator with protected storage.
set -eu
umask 077
dir=${1:?new private backup directory required}
mkdir -m 700 "$dir"
cd "$dir"
test "$(psql -XAtq -v ON_ERROR_STOP=1 -d re8ch_billing -c "select not pg_is_in_recovery() and current_database()='re8ch_billing'")" = t
pg_dump -Fc -d re8ch_billing -f before-143.dump
pg_restore --list before-143.dump > inventory
grep -q ' TABLE billing usage_events ' inventory
grep -q ' TABLE payment siren_self_orders ' inventory
pg_restore --file=/dev/null before-143.dump
if command -v sha256sum >/dev/null 2>&1; then
  sha256sum before-143.dump > SHA256SUMS
  sha256sum -c SHA256SUMS
else
  shasum -a 256 before-143.dump > SHA256SUMS
  shasum -a 256 -c SHA256SUMS
fi

#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
tmp=$(mktemp -d)
export PGHOST="$tmp" PGPORT=55120 PGUSER=postgres PGDATABASE=postgres
initdb -D "$tmp/db" -U postgres -A trust --no-locale -E UTF8 >/dev/null
pg_ctl -D "$tmp/db" -l "$tmp/log" -o "-c listen_addresses='' -k $tmp -p $PGPORT" -w start
trap 'pg_ctl -D "$tmp/db" -m fast -w stop && rm -rf "$tmp"' EXIT
psql -Xq -v ON_ERROR_STOP=1 -f install.sql
psql -Xq -v ON_ERROR_STOP=1 <<'SQL'
create role developer;
create schema api authorization developer;
insert into live_sql.enrolled select oid,nspname from pg_namespace where nspname='api';
listen pgrst;
set role developer;
create table api.sample (id int);
alter table api.sample add column label text;
create function api.demo(i int) returns int language sql as $$
-- version: 20261223T0900
select i+1 $$;
create function api.demo(i bigint) returns bigint language sql as $$
-- version: 20261223T0900
select i+2 $$;
begin;
create or replace function api.demo(i int) returns int language sql as $$
-- version: 20261223T090100
select i+3 $$;
rollback;
do $check$
declare tag text;
begin
 foreach tag in array array['','-- version: 20261223T085900','-- version: 20261223T090000'] loop
  begin
    execute format('create or replace function api.demo(i int) returns int language sql as %L',tag||chr(10)||'select i+4');
    raise exception 'accepted stale replacement';
  exception when raise_exception then
    if sqlerrm not like 'stale or missing%' then raise; end if;
  end;
 end loop;
 if api.demo(1) <> 2 or api.demo(1::bigint) <> 3 then raise exception 'wrong version'; end if;
 if has_schema_privilege(current_user,'live_sql','usage') then raise exception 'ledger readable'; end if;
end $check$;
create or replace function api.demo(i int) returns int language sql as $$
-- version: 20261223T090001
select i+5 $$;
drop table api.sample;
reset role;
select action,object_key,version from live_sql.history order by revision;
SQL
git init -q "$tmp/private"
git -C "$tmp/private" config liveSql.private true
./snapshot.sh "$tmp/private"
file="$tmp/private/postgres.sql.txt"
cp "$file" "$tmp/baseline"
test "$(grep -c 'CREATE FUNCTION api.demo' "$file")" = 2
! grep -q 'CREATE TABLE live_sql' "$file" || exit 1
./snapshot.sh "$tmp/private"
test "$(psql -XAtqc 'select count(*) from live_sql.history')" = 6
cmp "$tmp/baseline" "$file"

# Run only from eighti-inbox-v1/test.sh, inside the disposable socket-only fixture.
[[ "$PGHOST" = /tmp/eighti.* && -f "$PGHOST/db/postmaster.pid" ]]
src=operations/migrations/eighti-peer-v1/install.sql
# Keep the fixture repeatable after the fixed live trial ends.
sed "s/'2027-01-04 11:00:00+00'/now()+interval '167 hours'/" "$src" > "$PGHOST/peer.sql"
deny() {
  if sql -U supabase_admin -f "$PGHOST/peer.sql" 2>/dev/null; then exit 1; fi
}
sql -d re8ch_billing <<'SQL'
UPDATE eighti.inbox_routes SET expires_at=now()-interval '1 hour'
 WHERE agent_ref IN ('centurion-zenith','centurion-solaris');
CREATE TABLE public.original_routes AS TABLE eighti.inbox_routes;
CREATE TABLE public.original_grants AS TABLE eighti.inbox_grants;
SQL
sql -d re8ch_identity -c "UPDATE auth.users SET deleted_at=now() WHERE email='zenith@re8ch.com'"
deny
sql -d re8ch_identity -c "UPDATE auth.users SET deleted_at=NULL WHERE email='zenith@re8ch.com'"
sql -d re8ch_billing -c "UPDATE eighti.inbox_routes SET recipient='wrong' WHERE agent_ref='centurion-solaris'"
deny
sql -d re8ch_billing <<'SQL'
UPDATE eighti.inbox_routes r SET recipient=o.recipient FROM public.original_routes o WHERE r.route_ref=o.route_ref;
INSERT INTO eighti.inbox_grants VALUES ('re8ch','direct:centurion-zenith','other',now()+interval '1 hour');
SQL
deny
sql -d re8ch_billing -c "DELETE FROM eighti.inbox_grants WHERE sender='other'"
sql -U supabase_admin -f "$PGHOST/peer.sql"
deny
sql -d re8ch_billing <<'SQL'
DO $$
BEGIN
 ASSERT NOT EXISTS (SELECT * FROM public.original_routes WHERE agent_ref NOT IN ('centurion-zenith','centurion-solaris')
                    EXCEPT TABLE eighti.inbox_routes);
 ASSERT NOT EXISTS (TABLE public.original_grants EXCEPT TABLE eighti.inbox_grants);
 ASSERT (SELECT count(*)=4 FROM eighti.inbox_grants);
 ASSERT (SELECT count(*)=2 AND bool_and(g.expires_at=r.expires_at AND g.expires_at>now())
         FROM eighti.inbox_grants g JOIN eighti.inbox_routes r USING(tenant,route_ref)
         JOIN eighti.inbox_routes s ON s.recipient=g.sender
         WHERE r.agent_ref IN ('centurion-zenith','centurion-solaris')
           AND s.agent_ref IN ('centurion-zenith','centurion-solaris') AND s.recipient<>r.recipient);
 ASSERT NOT pg_has_role('supabase_admin','eighti_owner','SET');
 ASSERT NOT EXISTS (SELECT FROM eighti.inbox_messages);
END $$;
SQL

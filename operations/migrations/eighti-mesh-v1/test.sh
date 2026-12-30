# Source only from the private socket fixture.
[[ "$PGHOST" = /tmp/eighti.* && -f "$PGHOST/db/postmaster.pid" ]]
src=operations/migrations/eighti-mesh-v1/install.sql
mesh() { sql -U supabase_admin -f "$src"; }
sql -d re8ch_billing -c "INSERT INTO eighti.inbox_grants VALUES ('re8ch','direct:centurion-nebula','other',now()+interval '10 days')"
if mesh 2>/dev/null; then exit 1; fi
sql -d re8ch_billing -c "DELETE FROM eighti.inbox_grants WHERE sender='other'"
mesh
sql -d re8ch_billing <<'SQL'
DO $$
BEGIN
 ASSERT (SELECT count(*)=90 FROM eighti.inbox_grants WHERE expires_at>now());
 ASSERT (SELECT count(*)=100 FROM eighti.direct_lease_v1);
 ASSERT NOT EXISTS (SELECT FROM eighti.inbox_grants JOIN eighti.inbox_routes USING(tenant,route_ref) WHERE sender=recipient);
 ASSERT NOT pg_has_role('supabase_admin','eighti_owner','SET');
 ASSERT NOT EXISTS (SELECT FROM eighti.inbox_messages);
END $$;
CREATE TABLE public.mesh_original AS TABLE eighti.inbox_grants;
SQL
mesh
sql -d re8ch_billing <<'SQL'
DO $$ BEGIN ASSERT NOT EXISTS (TABLE public.mesh_original EXCEPT TABLE eighti.inbox_grants); END $$;
UPDATE eighti.direct_lease_v1 SET deadline=now()-interval '1 hour';
UPDATE eighti.inbox_grants g SET expires_at=l.deadline FROM eighti.direct_lease_v1 l WHERE g.route_ref=l.route_ref AND g.sender=l.sender;
UPDATE eighti.inbox_routes r SET expires_at=l.deadline FROM eighti.direct_lease_v1 l WHERE r.route_ref=l.route_ref AND l.sender='';
SQL
mesh
sql -d re8ch_billing -c "DO \$\$ BEGIN ASSERT (SELECT count(*)=90 FROM eighti.inbox_grants WHERE expires_at>now()); END \$\$;"
sql -d re8ch_identity -c "UPDATE auth.users SET deleted_at=now() WHERE email='aurora@re8ch.com'"
mesh
sql -d re8ch_billing -c "DO \$\$ BEGIN ASSERT (SELECT count(*)=72 FROM eighti.inbox_grants WHERE expires_at>now()); END \$\$;"
sql -d re8ch_identity -c "UPDATE auth.users SET deleted_at=NULL WHERE email='aurora@re8ch.com'"
sql -d re8ch_billing -c "DELETE FROM eighti.inbox_grants WHERE route_ref='direct:centurion-nebula'"
mesh
sql -d re8ch_billing -c "DO \$\$ BEGIN ASSERT (SELECT count(*)=81 FROM eighti.inbox_grants WHERE expires_at>now()); END \$\$;"

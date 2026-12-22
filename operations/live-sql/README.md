# Database change capture

Run ./check.sh with a patched PostgreSQL client and server on PATH in a clean local environment. No network listener is created.

Review install.sql as a privileged per-database migration. It creates database-wide event triggers. Leave schemas unenrolled until the owner has reviewed existing DDL, function bodies, retention and export access. Enroll a trusted application schema with an explicit insert from pg_namespace selecting oid and nspname. Remove that row to stop capture for that schema before renaming or dropping it.

The first CREATE OR REPLACE with a leading body comment such as `-- version: 20261223T090001` establishes a floor per signature. Use increasing UTC+8 date/time labels. Existing objects have no baseline until written. The label check is lexical. It does not validate calendar dates or prevent ALTER, rename or DROP. History records direct drops and DDL metadata transactionally. PostgREST listeners receive schema reload notifications after commit.

For a scheduled review job, use a dedicated private checkout with local git config liveSql.private true, an explicit PGDATABASE and a read-only connection with access to live_sql.enrolled and the application schemas. Run ./snapshot.sh /path/to/private-checkout once per database. Use distinct checkouts per cluster. Keep enrollment stable during export. Only simple lower-case schema names are supported. The job stages a schema-only text diff including function definitions. Review for embedded secrets before signing and publishing internally. Never publish snapshots here or replay review text as migrations. No scheduling, push or runtime installation is enabled by this directory.

## Existing Studio targets

The operator HTTP contract lives in site/openapi/studio-admin.json. Each server also offers /api/mcp. Neither endpoint is a tenant grant. Keep dashboard authentication in operator custody. Treat transport failure as unknown completion.

For existing databases without event trigger privileges, run mirror.py from the management Mac. It queries selected application namespaces via the current management context and verifies the database name, primary and schema count. It writes table structure and routine definitions into a local-only private Git repository at ~/.local/share/biziops-schema. Configure a signing identity in that checkout and rerun if signing fails. Inspect the first diff privately. Run install-mirror.py to refresh hourly during the logged-in Mac session. To stop, boot out gui/$UID/com.biziops.schema-mirror with launchctl and remove its LaunchAgent plist. Logs live in ~/.local/share/com.biziops.schema-mirror.

This periodic comparison can miss intermediate changes. It excludes data, grants, RLS policies and triggers and is unsuitable for disaster recovery. It does not require installing the optional event triggers. A full schema-only export for databases using enrollment is separately available via snapshot.sh.

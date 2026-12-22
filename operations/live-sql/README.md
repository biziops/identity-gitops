# Database change capture

Run ./check.sh with a patched PostgreSQL client and server on PATH in a clean local environment. No network listener is created.

Review install.sql as a privileged per-database migration. It creates database-wide event triggers. Leave schemas unenrolled until the owner has reviewed existing DDL, function bodies, retention and export access. Enroll a trusted application schema with an explicit insert from pg_namespace selecting oid and nspname. Remove that row to stop capture for that schema before renaming or dropping it.

The first CREATE OR REPLACE with a leading body comment such as `-- version: 20261223T090001` establishes a floor per signature. Use increasing UTC+8 date/time labels. Existing objects have no baseline until written. The label check is lexical. It does not validate calendar dates or prevent ALTER, rename or DROP. History records direct drops and DDL metadata transactionally. PostgREST listeners receive schema reload notifications after commit.

For a scheduled review job, use a dedicated private checkout with local git config liveSql.private true, an explicit PGDATABASE and a read-only connection with access to live_sql.enrolled and the application schemas. Run ./snapshot.sh /path/to/private-checkout once per database. Use distinct checkouts per cluster. Keep enrollment stable during export. Only simple lower-case schema names are supported. The job stages a schema-only text diff including function definitions. Review for embedded secrets before signing and publishing internally. Never publish snapshots here or replay review text as migrations. No scheduling, push or runtime installation is enabled by this directory.

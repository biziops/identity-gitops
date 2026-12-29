"""Exercise the catalog chain in a private, disposable PostgreSQL cluster."""
import os
import yaml
from pathlib import Path
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
SETUP = """
CREATE ROLE re8ch_billing_owner;
CREATE ROLE re8ch_catalog_migrator;
CREATE ROLE re8ch_billing_migrator;
CREATE ROLE billing_commerce_runtime;
GRANT re8ch_billing_owner TO re8ch_billing_migrator;
GRANT billing_commerce_runtime TO re8ch_billing_migrator WITH ADMIN OPTION;
ALTER DATABASE postgres OWNER TO re8ch_billing_owner;
CREATE SCHEMA commerce_api AUTHORIZATION re8ch_billing_migrator;
GRANT USAGE ON SCHEMA commerce_api TO billing_commerce_runtime;
"""


def main():
    pg = Path(subprocess.check_output(
        [os.getenv("PG_CONFIG", "pg_config"), "--bindir"], text=True
    ).strip())
    # Do not inherit libpq connection/service options or user psql profiles.
    env = {k: v for k, v in os.environ.items() if not k.startswith("PG")}
    with tempfile.TemporaryDirectory(prefix="catalog-hc-", dir="/tmp") as work:
        data = Path(work) / "data"
        env.update(PGHOST=work, PGDATABASE="postgres", PGUSER="postgres",
                   PGOPTIONS="-c client_min_messages=warning")

        def run(binary, *args, **kwargs):
            subprocess.run([pg / binary, *args], cwd=HERE, env=env,
                           check=True, text=True, **kwargs)

        run("initdb", "-D", data, "--no-locale", "-E", "UTF8", "-U", "postgres",
            "--auth-local=trust", "--auth-host=reject", stdout=subprocess.DEVNULL)
        run("pg_ctl", "-D", data, "-l", Path(work) / "server.log",
            "-o", f"-k {work} -c listen_addresses=''", "-w", "start")
        try:
            source = HERE.parents[1] / "releases/legacy-installation/inputs/billing-runtime-authority-migrations.yaml"
            with source.open() as stream:
                authority, = [doc["data"]["migration.sql"] for doc in yaml.safe_load_all(stream)
                              if "bifurcate.tool_publications" in doc.get("data", {}).get("migration.sql", "")]
            run("psql", "-Xq", "-v", "ON_ERROR_STOP=1", "-c", SETUP, "-c", "create extension pgcrypto", "-c", authority,
                "-f", "../catalog-audience-v3/migration.sql",
                "-f", "../catalog-notifications-v1/migration.sql",
                "-f", "migration.sql", "-f", "migration.sql", "-f", "test.sql",
                "-f", "../catalog-openapi-v1/migration.sql",
                "-f", "../catalog-openapi-v1/migration.sql",
                "-f", "../catalog-openapi-v1/test.sql",
                "-f", "../catalog-provider-v1/migration.sql",
                "-f", "../catalog-provider-v1/migration.sql",
                "-f", "../catalog-provider-v1/test.sql",
                "-f", "../catalog-native-mcp-v1/migration.sql",
                "-f", "../catalog-native-mcp-v1/migration.sql",
                "-f", "../catalog-invocation-v1/migration.sql",
                "-f", "../catalog-invocation-v1/migration.sql",
                "-f", "../catalog-approval-v1/migration.sql",
                "-f", "../catalog-approval-v1/migration.sql",
                "-f", "../catalog-approval-v1/test.sql",
                "-f", "test.sql",
                "-c", "set test.own_review='yes'", "-f", "test.sql",
                "-f", "../catalog-native-mcp-v1/test.sql",
                "-f", "../catalog-merchant-v1/test.sql",
                "-f", "../catalog-invocation-v1/test.sql",
                "-f", "../catalog-collaboration-v1/setup.sql",
                "-f", "../catalog-collaboration-v1/migration.sql",
                "-f", "../catalog-collaboration-v1/migration.sql",
                "-f", "../catalog-collaboration-v1/test.sql",
                "-f", "../catalog-installed-v1/migration.sql",
                "-f", "../catalog-installed-v1/migration.sql",
                "-f", "../catalog-installed-v1/test.sql",
                "-f", "../catalog-publication-v1/migration.sql",
                "-f", "../catalog-publication-v1/migration.sql",
                "-v", "document=" + (HERE.parent / "catalog-publication-v1/directory.json").read_text(),
                "-v", "catalog_document=" + (HERE.parent / "catalog-publication-v1/tool-catalog.json").read_text(),
                "-f", "../catalog-publication-v1/test.sql",
                "-f", "../catalog-eighti-meta-v1/migration.sql",
                "-f", "../catalog-eighti-meta-v1/migration.sql",
                "-v", "meta_document=" + (HERE.parent / "catalog-eighti-meta-v1/meta.json").read_text(),
                "-f", "../catalog-eighti-meta-v1/test.sql")
            if int(subprocess.check_output([pg / "psql", "-XAtc", "show server_version_num"], env=env)) >= 160000:
                run("psql", "-Xq", "-v", "ON_ERROR_STOP=1", "-c", "alter database postgres rename to re8ch_billing", "-d", "template1")
                env['PGDATABASE'] = "re8ch_billing"
                cm, _ = yaml.safe_load_all((HERE.parents[2] / "clusters/re8ch/catalog-direct.yaml").read_text())
                upgrade = cm["data"]["migration.sql"]
                run("psql", "-Xq", "-v", "ON_ERROR_STOP=1", "-f", "../catalog-direct-v1/setup.sql",
                    "-c", upgrade, "-c", upgrade, "-c", "reset session authorization",
                    "-f", "../catalog-direct-v1/test.sql", "-f", "../catalog-provider-v1/test.sql")
        finally:
            run("pg_ctl", "-D", data, "-m", "fast", "-w", "stop")
    print("PASS: isolated catalog audience, notifications and public lifecycle")


if __name__ == "__main__":
    main()

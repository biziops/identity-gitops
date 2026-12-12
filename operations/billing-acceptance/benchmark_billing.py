"""Operator HOT RECHECK. Clone installed DDL only and run the real API in isolation."""
import argparse
from datetime import datetime, timedelta, timezone
from decimal import Decimal
import hashlib
import json
import os
from pathlib import Path
import re
import resource
import secrets
import shutil
import signal
import subprocess
import tempfile

from native_fixture import Fixture
from native_scenarios import Scenarios


def require(ok, label):
    if not ok:
        raise RuntimeError(label)


def validate_trace(trace):
    operations = ["reserve", "capture", "refund", "refund", "release"]
    require([s["op"] for s in trace] == operations, "incomplete billing trace")
    for step in trace:
        require(all(type(step[k]) is int and 0 <= step[k] <= 10000
                    for k in ("amount", "wallet", "escrow", "supplier"))
                and step["amount"] > 0, "invalid trace atoms")


def compare(step, wallet, escrow, provider, platform):
    observed = (wallet, escrow, provider + platform)
    require(observed == (step["wallet"], step["escrow"], step["supplier"]),
            step["op"] + " differs from Lean")
    require(sum(observed) == 10000 and min(wallet, escrow, provider, platform) >= 0,
            "unbalanced or negative position")


class Benchmark(Scenarios):
    def __init__(self, fixture):
        super().__init__(fixture.root)
        self.command = fixture.command
        self.fixture = fixture

    def exercise(self, trace):
        unit = "ACCEPT_B_" + self.run.upper()
        require(self.command({"action": "register_unit", "unit": unit})["http"] == 200, "unit")
        wallets = {a: self.api("wallet", a, "POST", "/v1/credit-ledger/wallets",
                               {"owner_kind": "personal", "unit": unit}, status=201)["id"]
                   for a in ("consumer", "provider", "foreign")}
        self.command({"action": "genesis", "wallet": wallets["consumer"], "unit": unit, "amount": "10000"})
        model = self.api("model", "provider", "POST", "/v1/bifurcate/models", {
            "owner_account": wallets["provider"], "name": "bench-" + self.run, "revision": "1",
            "meter": "tokens", "measurement_unit": "token", "bundle_quantity": "1",
            "price_atoms": "1", "public": True}, status=201)
        now = datetime.now(timezone.utc)
        start = (now - timedelta(minutes=2)).isoformat()
        reserve, capture, *tail = trace
        body = {"model": model["id"], "wallet": wallets["consumer"], "resource_ref": "bench:" + self.run,
                "capacity": "10000", "starts": start, "ends": (now + timedelta(hours=1)).isoformat(),
                "allow_provider": True, "budget_atoms": str(reserve["amount"])}
        quotas = "/v1/bifurcate/quotas"
        q = self.api("reserve", "consumer", "POST", quotas, body, "quota", 201)
        require(self.api("replay", "consumer", "POST", quotas, body, "quota", 201) == q, "reserve replay")
        qp = quotas + "/" + q["id"]
        self.api("isolation", "foreign", "GET", qp, status=403)

        def observe(step):
            positions = {}
            for actor, wid in wallets.items():
                path = "/v1/credit-ledger/wallets/" + wid
                positions[actor] = int(self.api("balance", actor, "GET", path)["balance"])
                rec = self.api("reconcile", actor, "GET", path + "/reconciliation")
                require(rec["balanced"] is True and rec["missing_transfers"] == "0", "reconciliation")
            require(positions["foreign"] == 0, "unrelated wallet changed")
            escrow = int(self.api("escrow", "consumer", "GET", qp)["escrow_balance"])
            platform = int(self.fixture.sql("""
                select coalesce(sum(billing.gnc_balance(id)),0) from billing.accounts
                where unit=:'unit' and owner_kind='system' and owner_ref='revenue';
            """, {"unit": unit}))
            compare(step, positions["consumer"], escrow, positions["provider"], platform)

        observe(reserve)
        measurements = "/v1/bifurcate/measurements"
        event = {"quota": q["id"], "event_id": self.run + ":usage", "quantity": str(capture["amount"]),
                 "start": start, "end": (now - timedelta(seconds=1)).isoformat(), "evidence_sha256": "a"*64}
        m = self.api("measure", "consumer", "POST", measurements, event, status=201)
        require(m["charge_atoms"] == event["quantity"], "charge")
        path = measurements + "/" + m["id"]
        settled = self.api("capture", "provider", "POST", path + "/settle")
        require(self.api("replay", "provider", "POST", path + "/settle") == settled, "capture replay")
        observe(capture)
        refunds = path + "/refunds"
        self.api("unauthorized", "consumer", "POST", refunds, {"amount": "1"}, "denied", 403)
        self.api("excess", "provider", "POST", refunds, {"amount": str(capture["amount"] + 1)}, "excess", 400)
        observe(capture)
        for i, step in enumerate(tail[:-1]):
            args = ("provider", "POST", refunds, {"amount": str(step["amount"])}, f"refund{i}", 201)
            r = self.api("refund", *args)
            require(self.api("replay", *args) == r, "refund replay")
            observe(step)
        before = self.api("unspent", "consumer", "GET", qp)
        require(before["escrow_balance"] == str(tail[-1]["amount"]), "release amount")
        self.api("release", "consumer", "POST", qp + "/close")
        observe(tail[-1])
        require(self.api("quota reconciliation", "consumer", "GET", qp + "/reconciliation")["balanced"]
                is True, "quota reconciliation")
        require(Decimal(self.api("usage", "consumer", "GET", qp)["consumed"]) == capture["amount"], "usage erased")


def postgres(*args):
    return subprocess.run(["sudo", "-u", "postgres", *args], capture_output=True,
                          check=True, text=True).stdout


def prepare(fixture, source, seed):
    schemas = ["billing", "payment", "payment_api", "commerce", "commerce_api",
               "bifurcate_metering", "gnucash"]
    ddl = postgres("pg_dump", "--schema-only", "--no-comments",
                   *["--schema=" + s for s in schemas], "--dbname=" + source)
    # Only static chart definitions from the reviewed native book template.
    raw = seed.read_bytes()
    require(hashlib.sha256(raw).hexdigest() ==
            "11ef2d469e480c177e68115fa485d9b3decf6af6ccdf9161011b5410bbddcde7", "unexpected chart source")
    sql = raw.decode()
    chart = sql[sql.index("insert into billing.gnc_book_control"):sql.index("create function billing.gnc_unit_ensure")]
    fixture.sql("create extension pgcrypto; begin isolation level serializable;\n" + ddl + "\n" + chart + """
        update billing.gnc_book_control set writer='gnucash-sql-serializable',cutover_at=now();
        insert into billing.platform_fee_versions(basis_points,source_ref) values(1000,'synthetic-acceptance');
        commit;
    """)


def run(args):
    require(__debug__, "optimized Python disables native fixture assertions")
    require(re.fullmatch(r"[a-z][a-z0-9_]*", args.source_database), "invalid schema source")
    trace = json.loads(args.traces.read_text())["billing"]
    validate_trace(trace)
    database = "biziops_accept_222_bench_" + secrets.token_hex(8)
    with tempfile.TemporaryDirectory(dir="/var/tmp", prefix="billing-check-") as tmp:
        root = Path(tmp)
        for name in ("postgrest", "billing-api"):
            shutil.copy(args.assets/name, root/name)
            expected = args.billing_sha256 if name == "billing-api" else args.postgrest_sha256
            require(hashlib.sha256((root/name).read_bytes()).hexdigest() == expected, "binary mismatch")
        (root/"fixture.json").write_text(json.dumps({"database": database, "purpose": "native-billing-222"}))
        fixture = Fixture(root, json.loads((args.assets/"profile.json").read_text()))
        postgres("createdb", "--template=template0", database)
        try:
            prepare(fixture, args.source_database, args.seed)
            fixture.start()
            Benchmark(fixture).exercise(trace)
        finally:
            signal.alarm(0)
            try:
                result = fixture.cleanup()
            finally:
                postgres("dropdb", "--force", database)
            require(result["api_processes_stopped"] and all(
                result[actor] == {"logout": True, "refresh_revoked": True, "account_deleted": True}
                for actor in fixture.identities), "fixture cleanup incomplete")
        return {"component": "billing", "mode": "isolated-schema", "lean_match": True,
                "reconciled": True, "cleanup_verified": True, "external_cash": False,
                "binary_sha256": hashlib.sha256((root/"billing-api").read_bytes()).hexdigest(),
                "trace_sha256": hashlib.sha256(json.dumps(trace, sort_keys=True).encode()).hexdigest()}


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--billing-sha256", required=True)
    parser.add_argument("--postgrest-sha256", required=True)
    parser.add_argument("--assets", required=True, type=Path)
    parser.add_argument("--source-database", required=True)
    parser.add_argument("--traces", type=Path, default=Path("formal/assurance/traces.json"))
    parser.add_argument("--seed", type=Path, default=Path("sql/081_billing_gnucash_schema.sql"))
    os.umask(0o077)
    resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
    def terminate(*_):
        raise SystemExit("billing benchmark interrupted")
    signal.signal(signal.SIGTERM, terminate)
    signal.signal(signal.SIGALRM, terminate)
    signal.alarm(600)
    print(json.dumps(run(parser.parse_args())))

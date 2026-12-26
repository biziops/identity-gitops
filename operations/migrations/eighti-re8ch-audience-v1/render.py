"""Render one audited supplier decision. This program never connects to a database."""
import argparse
from hashlib import sha256
from pathlib import Path

HERE = Path(__file__).resolve().parent
CHECK = HERE.parent / "eighti-re8ch-preflight-v1" / "preflight.sql"
PIN = "831046498b82434482e5c0f7512cf3b5b7d3183d22813cc92a57d4d70454e47a"


def render(mode):
    # Reuse #689's reviewed CTEs without executing its separate snapshots.
    data = CHECK.read_bytes()
    if sha256(data).hexdigest() != PIN:
        raise ValueError("review the changed installation preflight before rendering")
    sql = data.decode("utf-8")
    checks = sql[sql.index("with expected("):sql.index("\nselect jsonb_agg(to_jsonb(f)")]
    template = (HERE / "audience.sql").read_text()
    if template.count("@checks@") != 1 or not template.endswith("@finish@\n"):
        raise ValueError("unexpected audience transaction boundary")
    return template.replace("@checks@", checks).replace(
        "@finish@", "commit;" if mode == "apply" else "rollback;"
    )


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("mode", choices=("rehearse", "apply"))
    print(render(cli.parse_args().mode), end="")

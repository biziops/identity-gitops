"""Regenerate both API oracles with the pinned Lean toolchain."""
import argparse
import json
import os
from pathlib import Path
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent


def generate():
    routes = subprocess.check_output(["lean", "-DwarningAsError=true", "--run", "Provider.lean"], cwd=HERE)
    if routes != (HERE.parents[1] / "functions/site-sign-in/provider.gen.mjs").read_bytes():
        raise SystemExit("Provider.lean and Worker routes disagree")
    subprocess.run(["lean", "-DwarningAsError=true", "--run", "LiteLLM.lean"], cwd=HERE, check=True)
    subprocess.run(["lean", "-DwarningAsError=true", "--run", "Stalwart.lean"], cwd=HERE, check=True)
    subprocess.run(["lean", "-DwarningAsError=true", "Preferences.lean"], cwd=HERE, check=True)
    with tempfile.TemporaryDirectory() as tmp:
        subprocess.run(["lean", "-DwarningAsError=true", "-o", f"{tmp}/Delegation.olean",
                        "Delegation.lean"], cwd=HERE, check=True)
        cases = Path(tmp) / "paths.jsonl"
        with cases.open("w") as output:
            subprocess.run(["lean", "-DwarningAsError=true", "--run", "Paths.lean"],
                           cwd=HERE, env={**os.environ, "LEAN_PATH": tmp}, stdout=output, check=True)
        subprocess.run(["go", "test", "-count=1", "./pkg/delegation"], cwd=HERE.parents[1],
                       env={**os.environ, "LEAN_PATH_CASES": str(cases)}, check=True)
        subprocess.run(["lean", "-DwarningAsError=true", "Harbor.lean"], cwd=HERE,
                       env={**os.environ, "LEAN_PATH": tmp}, check=True)
        subprocess.run(["lean", "-DwarningAsError=true", "-o", f"{tmp}/Accounting.olean",
                        "Accounting.lean"], cwd=HERE.parent / "api", check=True)
        result = subprocess.run(
            ["lean", "-DwarningAsError=true", "--run", "Trace.lean"], cwd=HERE,
            env={**os.environ, "LEAN_PATH": tmp}, text=True, stdout=subprocess.PIPE)
        if result.returncode:
            raise SystemExit(result.stdout or "Lean trace generation failed")
    return json.dumps(json.loads(result.stdout), indent=2, sort_keys=True) + "\n"


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--write", action="store_true", help="refresh the reviewable fixture")
    args = parser.parse_args()
    fixture = HERE / "traces.json"
    generated = generate()
    if args.write:
        fixture.write_text(generated)
    elif fixture.read_text() != generated:
        raise SystemExit("oracle mismatch: inspect the Lean changes and regenerate with --write")

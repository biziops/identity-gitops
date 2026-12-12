#!/bin/bash
# Run from the Identity GitOps checkout. Build the pinned submodule first.
set -euo pipefail
dest=$1
engine=${2:-tools/hotcheck}
mkdir -p "$dest"
cp operations/live/*.{py,sql} operations/billing-acceptance/native_fixture.py hotcheck/{session*,billing*,bifurcate*}.yaml \
   formal/assurance/traces.json api/contracts/bifurcate-credit-ledger.json "$engine/live" "$dest/"

#!/usr/bin/env bash
# The drill of check.sh against edge.mjs. Needs wrangler, miniflare and playwright-core in NODE_PATH.
set -euo pipefail
cd "$(dirname "$0")"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export TEST_KEY="$tmp/key" TEST_CERT="$tmp/cert"
openssl req -x509 -newkey rsa:2048 -nodes -keyout "$TEST_KEY" -out "$TEST_CERT" -days 1 -subj /CN=localhost 2>/dev/null
"${WRANGLER:-wrangler}" deploy drill-edge.mjs --dry-run --outdir "$tmp/out" -c wrangler.edge.jsonc >/dev/null
EDGE="$tmp/out/drill-edge.js" node chrome.mjs

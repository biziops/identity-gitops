#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
helm lint .
test -z "$(helm template test .)"
helm template test . --set requestCertificate=true | grep 'name: re8ch-service-dns01'
helm template test . --set enabled=true | grep 'name: "bzops-issuer-runtime-db"'
helm template init . --set migrate=true --set-file schemaSql=../../functions/site-sign-in/broker/store.sql | grep 'name: "bzops-issuer-db"'
for opts in enabled=true,migrate=true enabled=true,databaseSecret=bzops-issuer-db migrate=true enabled=true,image=latest; do
  if helm template test . --set "$opts" >/dev/null 2>&1; then exit 1; fi
done
# The runtime never sees the owner password.
if helm template test . --set enabled=true | grep -A1 'bzops-issuer-db' | grep -E 'key: (password|uri)'; then exit 1; fi
helm template test . --set enabled=true,originHost=issuer.example | grep 'hostname: bzops.net'
# The shared gateway's Envoy rejects the System roots, although the policy reads Accepted.
if grep -rn '^ *wellKnownCACertificates:' templates; then exit 1; fi
helm template test . --set enabled=true,originHost=issuer.example | grep -- '-----BEGIN CERTIFICATE-----'

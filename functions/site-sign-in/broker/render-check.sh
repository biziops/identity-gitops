#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
for repo in network storage; do
  chart="${GITOPS_ROOT:?}/$repo-gitops-idp/operations/biziops-login"
  helm lint "$chart"
  test -z "$(helm template trial "$chart")"
  helm template trial "$chart" --set enabled=true --set "image=local/login@sha256:$(printf '%064d' 0)" --set cookieSecret=fixture |
    node -e 'const [cfg,svc,dep]=require("yaml").parseAllDocuments(require("fs").readFileSync(0,"utf8")).map(d=>d.toJS()); if(dep.kind!=="Deployment" || svc.kind!=="Service")process.exit(1);console.log(cfg.data["site.json"])' > "$tmp/$repo.json"
done
RENDERED_SITES="$tmp/network.json:$tmp/storage.json" bash check.sh

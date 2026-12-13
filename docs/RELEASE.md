# Versioned installation · 版本安装

Publish a stable GitHub Release on validated main, or push one new stable tag after validation.
Use one of auth, supabase-identity, supabase-billing, payments, observability-ai followed by
`-vMAJOR.MINOR.PATCH`. Example: `auth-v1.0.0`. Never move an existing version.
The version describes a deployment bundle. To change application code first run
product-release, verify the signed image and review its pinned digest in the release source.

在主分支验证通过后，为一个服务推送正式标签或发布 GitHub Release。版本对应部署包。
更新应用程序需先构建产品镜像，再通过代码审查固定镜像摘要。
预发布、旧提交、服务不匹配、校验失败均不能自动安装。

1. Version dispatch checks the tag, main SHA and validation. A tag push creates a release if absent.
2. static-release on main signs the GHCR bundle, creates GitHub provenance and attaches
   bundle.json. Check the digest with `gh attestation verify oci://IMAGE@DIGEST --repo biziops/identity-gitops`.
3. RE8CH uses release-executor-identity-access with KUBE_API_SERVER, KUBE_API_CA_PEM
   and short-lived OIDC. The reviewed contract fixes the audience and permitted objects.
4. On success or failure a separate read-only observation is dispatched. Daily observations
   use release-reconciler-identity-access. No status event triggers an install.
5. For a customer-requested retry use static-release on main with the exact contract,
   publish, execute, reuse_digest and reuse_source_commit from the signed release.
   Reconcile instead replays accepted state. Review health and HOT CHECK separately.

安装后及每日巡检只读。客户授权维护者可在 Actions 手动重放已接受版本，或按签名摘要重试。
订阅范围为现有 RE8CH 合同。新增客户需单独配置环境、OIDC 授权、合同和订阅。

## Public delivery requirement · 客户下载要求

A release is usable only if someone starting with an empty machine can download the
source revision, installer, packages and every runtime image without a GitHub login,
access request, password or a preloaded cache. Product maintainers own broken links
and missing access. Reproduce from the published instructions, repair, and rerun
install, upgrade, simulated failed download and restore. Record results per channel.
Keep the old deployment and its data intact on any missing required download.

客户不需要登录 GitHub、申请权限、填写口令或找人开通。产品维护者负责修复下载失败。
发布前用全新机器按说明验证源码、安装包、运行镜像、首次安装、升级、失败保留旧版及恢复。
未通过的渠道必须明确标记，不能用内部构建或部署成功替代客户验收。

The current bundle.json is a **managed deployment receipt**, not a standalone
installer. Never publish a customer's rendered bundle, database, grant, environment
or signing material. Ship a separate portable installer with configuration inputs
and verified image digests. Audit every layer, history and provenance before asking
for explicit approval for a new public distribution. Do not change package
visibility as a side effect of a release.

Run `python3 operations/releases/customer_download.py inventory` from the repository root with Python 3,
PyYAML and skopeo. The delivery check uses the selected release bundle, including
init containers. It runs before retirement and apply. Empty image lists are valid
for configuration-only bundles. Check customer connectivity and rollout separately.

### What to distribute

| Capability | Existing artifact | Boundary |
| --- | --- | --- |
| Identity | pg-identity | Go authentication gateway. PostgreSQL is a separate customer dependency. |
| Billing | pg-billing | Payment and credit ledger API. No data directory or customer books. |
| Commerce | commerce-api | Install only for commerce operations. |
| Bifurcate | Collector wheel or chart | The bundled chart uses the public Python runtime. The collector image is an alternative. |
| Catalog | Service, price version and price component definitions | Export schema only. Exclude registrations, tenant records, prices, history and client settings. |
| Operations | credential-rotator | Optional operator job. Never include credentials in a distribution. |
| Customer web | User Hub | Customer website hosted separately. An Identity install needs a configured callback, not a copy of this site. |

A deployment inventory is not a list of products to build. For managed upgrades verify
the selected deployment's dependencies before changing any workload. For distribution,
keep the customer website, object-store avatar integration, and customer registry
mirrors separate. Verify whether a compatible upstream Auth image can replace the
mirror before shipping any new image. Do not omit checks on an installed dependency.

Generate the three empty Catalog tables for inspection with
`python3 operations/releases/catalog_schema.py > catalog-schema.sql`.
Use an empty database. This file documents the registration and pricing model only.
Production migrations also define authorization, triggers and ledger integration.
The exporter reads only the reviewed source file and has no database connection.

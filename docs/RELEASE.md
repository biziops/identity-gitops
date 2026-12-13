# Versioned installation · 版本安装

For new databases use the [SQL modules](../postgres/). These do not publish a container or trigger a customer rollout.

## Existing managed deployments only

Publish a stable GitHub Release on validated main, or push one new stable tag after validation.
Use one of auth, supabase-identity, supabase-billing, payments, observability-ai followed by
`-vMAJOR.MINOR.PATCH`. Example: `auth-v1.0.0`. Never move an existing version.
The version describes a deployment bundle. Keep existing runtime digests pinned until their callers have migrated. Independent image publishing is retired.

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

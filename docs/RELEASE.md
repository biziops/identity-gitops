# Versioned installation · 版本安装

For new databases use the [SQL modules](../postgres/). These do not publish a container or trigger a customer rollout.

## Existing managed deployments only

Validated service tags select one existing managed deployment. They do not
publish a GitHub Release or attach customer bundles to public downloads.
Keep current application images pinned until every caller has a replacement.

服务标签仅选择一个既有客户部署。使用经过验证的主分支修订，不自动创建公开发行版。
客户环境配置、账本、密钥和部署内容不属于 SQL 安装文件。

1. Push a new stable service tag on validated main. Never move tags.
2. The delivery workflow verifies the tag and signs the internal deployment bundle.
3. RE8CH uses release-executor-identity-access with KUBE_API_SERVER, KUBE_API_CA_PEM
   and short-lived OIDC. The reviewed contract fixes the audience and permitted objects.
4. On success or failure a separate read-only observation is dispatched. Daily observations
   use release-reconciler-identity-access. No status event triggers an install.
5. For a customer-requested retry use static-release on main with the exact contract,
   publish, execute, reuse_digest and reuse_source_commit from the signed deployment evidence.
   Reconcile instead replays accepted state. Review health and HOT CHECK separately.

安装后及每日巡检只读。客户授权维护者可在 Actions 手动重放已接受版本，或按签名摘要重试。
订阅范围为现有 RE8CH 合同。新增客户需单独配置环境、OIDC 授权、合同和订阅。

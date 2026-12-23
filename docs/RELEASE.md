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

## Siren checkout opt-in

The signed wallet registry must first be running with checkout disabled.
Verify the pg-billing migrations, both webhook destinations for each provider,
merchant identity and the presence of both versioned Secret bindings in
payments. Review the corresponding protected receipts without extracting keys.

Run `python operations/releases/siren_profile.py checkout` in a task
checkout. This edits only the two copies of the registry environment.
Review the Git diff and run `python operations/releases/compile_domain.py --check`.
Submit the declaration as a signed PR. After merge, publish a signed
`contracts/identity-access-domain-payments.yaml` bundle in static-release,
then reuse exactly that digest and source commit with `execute=true` and
`payment_registry_only=true`. The previous replica is retained during
rollout until both required credential references resolve. Confirm the new
Deployment generation, ready replicas and provider receipts. No credentials
are provided to the profile renderer or passed to Actions as inputs.

Enable recurring mandates separately after verifying processor eligibility.
Render `stripe-mandates`, `paypal-mandates` or `both-mandates` and repeat
the scoped release. Each selection is the complete list of enabled mandate
processors. Customer approval is still required for each purpose. The
`checkout` profile pauses mandate dispatch while allowing wallet receipts.
Reconcile outstanding transactions before returning to `disabled`. A profile
change and an image replacement require distinct releases.

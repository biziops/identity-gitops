# SQL installation / 纯 SQL 安装

## Global identity / 全局身份

Install [global_identity.sql](global_identity.sql) once in the central registry.
See [site sign-in](../functions/site-sign-in/README.md#optional-biziops-global-identity)
for the dedicated role, verified sign-ins and explicit confirmation.
全局身份映射只在共享注册库安装一次。每个登录源保留本地账号和原有授权。

## Hosted Supabase / 托管 Supabase

For a fresh project with Supabase Auth, use **only** [hosted/identity.sql](hosted/identity.sql)
for Identity. It replaces both session.sql and identity.sql. Verify SHA256SUMS
first. Run the whole file once in SQL Editor as the project database owner.
It requires unused core and api schemas, REFERENCES on auth.users(id) and
visibility of auth.sessions and auth.users through RLS. If denied, stop.
Do not change Auth ownership, grant BYPASSRLS or disable policies.

Expose only the new api schema in addition to the existing Data API settings.
After signing in with the project's Supabase client, call

```js
const api = supabase.schema('api')
const personal = await api.rpc('ensure_personal_organization')
if (personal.error) throw personal.error
const memberships = await api.rpc('my_organizations')
if (memberships.error) throw memberships.error
console.log(memberships.data)
```

The first call provisions an owner membership for the signed-in user.
Retries return the same reference. Suspended memberships require administrator
review. Each database is an independent identity domain. There is no account
linking across issuers. This entry point installs neither billing nor OAuth clients.

托管项目先启用 Supabase Auth，在新项目的 SQL Editor 中仅执行 hosted/identity.sql。
再将 api 加入 Data API 暴露列表，保留 core 为私有。使用项目自身的登录会话执行上例。
不需要 RE8CH 集群、共享密钥或历史账号。权限不足时停止，不修改 Auth 表或策略。
此脚本仅适用于新装，不要叠加下方的身份脚本。

## Separate database roles / 分角色安装

This is the fresh database path. Do not run it on an existing installation. The
scripts are transactional and deliberately stop on existing schemas. No container
build, client package, old ledger, cluster grant or customer configuration is needed.

| Script | Requirements | Provides |
| --- | --- | --- |
| [session.sql](session.sql) | GoTrue session owner | Session lookup without exposing the session table |
| [identity.sql](identity.sql) | Supabase auth.users, auth.sessions, anon, authenticated | Organization membership, row policies and my_organizations |
| [billing.sql](billing.sql) | Empty PostgreSQL 15+ database | Native GnuCash schema and chart, internal Credit accounts, service registration and price tables, Bifurcate measurements, settlement, refunds, reconciliation and journal |
| [self_service.sql](self_service.sql) | Both scripts in the same database under the same owner | Personal wallets, journals, model registration, quota, settlement and provider refunds using the current GoTrue session |

Run only the modules you need, with a non-superuser schema owner in a database
with private default privileges. Run session.sql first as the owner of auth.sessions with database CREATE permission.
Replace installer with the actual schema owner. Then reconnect as that owner.
Leave the auth tables and their row policies intact. Use the database connection already configured in your client.

    psql -X -v ON_ERROR_STOP=1 -v installer=installer -f postgres/session.sql
    # Reconnect as installer.
    psql -X -v ON_ERROR_STOP=1 -f postgres/identity.sql
    psql -X -v ON_ERROR_STOP=1 -f postgres/billing.sql
    psql -X -v ON_ERROR_STOP=1 -f postgres/self_service.sql

Only expose api via PostgREST. Never grant a browser role access to billing,
gnucash, payment_api or bifurcate_metering. Internal posting routines take trusted
actor arguments. Run them in serializable transactions and retry serialization
conflicts with the same event identifiers. Set an explicit platform fee policy
before accepting quotas. No customer records, opening funds or fee rate are seeded.

新库可分别安装身份和账本模块。身份依赖现有 Supabase Auth，账本可独立使用。
同库安装两个模块后才可选装个人查询。不要改写现有客户库，不要把内部记账函数直接开放给浏览器。
现有客户的 OAuth 回调、邮件、短信、外部支付、采集和凭据轮换仍由原运行服务处理。
此入口不迁移历史数据，也不替代现有客户的全部接口。升级前备份并在隔离库验证恢复。

Maintainers run bash postgres/tests/check.sh with PostgreSQL binaries on PATH.
compose.py is a maintenance check on the SQL already in Git. It is not used during
installation. Keep historical migrations unchanged.

Signed-in callers can use the api.bifurcate_* functions for their own personal
wallets. The optional SQL interface always supplies an empty organization list.
The trusted owner provisions wallets and sets the fee schedule. For HTTP writes
configure PostgREST to honor serializable transaction isolation. Never accept
actor or membership claims from request parameters.

## Verified SQL releases / SQL 版本校验

Use the SQL files listed in SHA256SUMS and SHA256SUMS from a single reviewed Git commit.
Run `shasum -a 256 -c SHA256SUMS` inside postgres before opening a database
connection. Stop on any missing file or mismatch. Keep the previous revision.
The upstream.images file pins the publisher images exercised by the fresh
installation tests. Existing installations need no image pull for SQL updates.

从同一已审核提交下载校验清单中的 SQL 文件和 SHA256SUMS。连接数据库前在 postgres
目录执行上述校验，缺失或不匹配就停止并保留旧版。upstream.images 记录新装
验收使用的上游原始镜像。已有数据库更新 SQL 无需重新下载镜像。

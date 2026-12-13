# SQL installation / 纯 SQL 安装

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

Use the four SQL files and SHA256SUMS from a single reviewed Git commit.
Run `shasum -a 256 -c SHA256SUMS` inside postgres before opening a database
connection. Stop on any missing file or mismatch. Keep the previous revision.
The upstream.images file pins the publisher images exercised by the fresh
installation tests. Existing installations need no image pull for SQL updates.

从同一已审核提交下载四个 SQL 文件和 SHA256SUMS。连接数据库前在 postgres
目录执行上述校验，缺失或不匹配就停止并保留旧版。upstream.images 记录新装
验收使用的上游原始镜像。已有数据库更新 SQL 无需重新下载镜像。

# biziops Identity GitOps

[新数据库纯 SQL 安装](postgres/) · 无需构建应用镜像。

[English](README.md) · [简体中文](README.zh-CN.md)

<!-- gitops-status:start -->
[![Identity](https://github.com/biziops/identity-gitops/actions/workflows/hotcheck-identity.yml/badge.svg?branch=main)](https://github.com/biziops/identity-gitops/actions/workflows/hotcheck-identity.yml)
[![Billing](https://github.com/biziops/identity-gitops/actions/workflows/hotcheck-billing.yml/badge.svg?branch=main)](https://github.com/biziops/identity-gitops/actions/workflows/hotcheck-billing.yml)
<!-- gitops-status:end -->

biziops 维护 PG Identity 和 PG Billing。Bifurcate 按授权配额记录用量，以内部 Credits 结算。RE8CH 提供集群资源，也是产品客户。

[项目主页](https://biziops.github.io/identity-gitops/zh-CN/) · [运行 API](https://biziops.github.io/identity-gitops/api/) · [版本发布](https://github.com/biziops/identity-gitops/releases) · [项目文档](https://github.com/biziops/identity-gitops/wiki) · [讨论区](https://github.com/biziops/identity-gitops/discussions)

## 客户部署

<!-- customer-deployments:start -->
| 客户 | 产品 | 交付记录 |
| --- | --- | --- |
| RE8CH | Identity | [![identity-auth](https://biziops.github.io/identity-gitops/customer-status/re8ch-identity-auth-deployment.svg)](https://github.com/biziops/identity-gitops/actions/runs/48908387281) [![identity-data](https://biziops.github.io/identity-gitops/customer-status/re8ch-identity-data-deployment.svg)](https://github.com/biziops/identity-gitops/actions/runs/49017738941) |
| RE8CH | Billing | [![billing](https://biziops.github.io/identity-gitops/customer-status/re8ch-billing-deployment.svg)](https://github.com/biziops/identity-gitops/actions/runs/49017497480) [![payments](https://biziops.github.io/identity-gitops/customer-status/re8ch-payments-deployment.svg)](https://github.com/biziops/identity-gitops/actions/runs/48977982009) |
| RE8CH | Bifurcate | [![metering](https://biziops.github.io/identity-gitops/customer-status/re8ch-metering-deployment.svg)](https://github.com/biziops/identity-gitops/actions/runs/48974242629) |
<!-- customer-deployments:end -->

上方状态徽章显示主分支契约测试结果。每个部署徽章显示单个服务的交付日期和最近一次公开的运行快照，并链接到该次交付记录，不是实时监控。查看[客户快照](customers/customers.json)了解历史状态，查看[线上验收](operations/live/README.md)了解业务验证方式。

[数据边界](docs/SUPPLIER-BOUNDARY.md) · [接口清单](api/contracts.json) · [职责划分](docs/DOMAIN-OWNERSHIP.md) · [Bifurcate 验收流程](hotcheck/bifurcate.arazzo.yaml)

[版本安装指南](docs/RELEASE.md)

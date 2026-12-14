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
| 客户 | 最近一次成功的原生交付 | 用量 |
| --- | --- | --- |
| RE8CH | [![RE8CH native receipt](https://img.shields.io/endpoint?url=https%3A%2F%2Fbiziops.github.io%2Fidentity-gitops%2Fcustomer-status%2Fre8ch-native.json)](https://biziops.github.io/identity-gitops/#customers) | [![RE8CH usage](https://img.shields.io/endpoint?url=https%3A%2F%2Fbiziops.github.io%2Fidentity-gitops%2Fcustomer-status%2Fre8ch-usage.json)](customers/USAGE.md) |
<!-- customer-deployments:end -->

上方状态徽章显示主分支契约测试结果。原生交付列记录最近一次成功的原生交付，超过声明的时限后显示 stale，不代表之后的交付结果或工作负载健康。用量列是客户自愿开启的粗粒度平台摘要（[采集方式](customers/USAGE.md)）。各服务的交付记录见 [customer-status/index.json](https://biziops.github.io/identity-gitops/customer-status/index.json)。查看[客户快照](customers/customers.json)了解历史状态，查看[线上验收](operations/live/README.md)了解业务验证方式。

[数据边界](docs/SUPPLIER-BOUNDARY.md) · [接口清单](api/contracts.json) · [职责划分](docs/DOMAIN-OWNERSHIP.md) · [Bifurcate 验收流程](hotcheck/bifurcate.arazzo.yaml)

[版本安装指南](docs/RELEASE.md)

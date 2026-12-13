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

| 客户 | Identity | Billing | Bifurcate |
| --- | --- | --- | --- |
| RE8CH | [网关 / OAuth](https://github.com/biziops/identity-gitops/actions/runs/48908387281) · [数据库接口 / Studio](https://github.com/biziops/identity-gitops/actions/runs/49017738941) | [Billing](https://github.com/biziops/identity-gitops/actions/runs/49017497480) · [原生支付](https://github.com/biziops/identity-gitops/actions/runs/48977982009) | [用量与集成](https://github.com/biziops/identity-gitops/actions/runs/48974242629) |

徽章显示主分支契约测试结果。表格链接到各服务独立的部署记录。查看[客户快照](customers/customers.json)了解历史状态，查看[线上验收](operations/live/README.md)了解业务验证方式。

[数据边界](docs/SUPPLIER-BOUNDARY.md) · [接口清单](api/contracts.json) · [职责划分](docs/DOMAIN-OWNERSHIP.md) · [Bifurcate 验收流程](hotcheck/bifurcate.arazzo.yaml)

[版本安装指南](docs/RELEASE.md)

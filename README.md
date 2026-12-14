# biziops Identity GitOps

[SQL installation for fresh databases](postgres/) · No application image build required.

[English](README.md) · [简体中文](README.zh-CN.md)

<!-- gitops-status:start -->
[![Identity](https://github.com/biziops/identity-gitops/actions/workflows/hotcheck-identity.yml/badge.svg?branch=main)](https://github.com/biziops/identity-gitops/actions/workflows/hotcheck-identity.yml)
[![Billing](https://github.com/biziops/identity-gitops/actions/workflows/hotcheck-billing.yml/badge.svg?branch=main)](https://github.com/biziops/identity-gitops/actions/workflows/hotcheck-billing.yml)
<!-- gitops-status:end -->

biziops maintains PG Identity and PG Billing. Bifurcate meters authorized usage against quotas for settlement in internal Credits. RE8CH provides cluster resources and uses the products.

[Project site](https://biziops.github.io/identity-gitops/) · [Try the APIs](https://biziops.github.io/identity-gitops/api/) · [Releases](https://github.com/biziops/identity-gitops/releases) · [Wiki](https://github.com/biziops/identity-gitops/wiki) · [Discussions](https://github.com/biziops/identity-gitops/discussions)

## Customer deployments

<!-- customer-deployments:start -->
| Customer | Last successful native apply | Usage |
| --- | --- | --- |
| RE8CH | [![RE8CH native receipt](https://img.shields.io/endpoint?url=https%3A%2F%2Fbiziops.github.io%2Fidentity-gitops%2Fcustomer-status%2Fre8ch-native.json)](https://biziops.github.io/identity-gitops/#customers) | [![RE8CH usage](https://img.shields.io/endpoint?url=https%3A%2F%2Fbiziops.github.io%2Fidentity-gitops%2Fcustomer-status%2Fre8ch-usage.json)](customers/USAGE.md) |
<!-- customer-deployments:end -->

The status badges above track contract checks on main. The native column records the last successful native apply and turns stale after the declared window; later attempts and workload health are not inferred from it. Usage is an opt-in, coarse platform summary ([how it is collected](customers/USAGE.md)). Per-service receipts are in [customer-status/index.json](https://biziops.github.io/identity-gitops/customer-status/index.json). See [customer snapshots](customers/customers.json) for historical observations and [live acceptance](operations/live/README.md) for business verification.

[Data boundary](docs/SUPPLIER-BOUNDARY.md) · [API inventory](api/contracts.json) · [Domain ownership](docs/DOMAIN-OWNERSHIP.md) · [Bifurcate checks](hotcheck/bifurcate.arazzo.yaml)

[Release guide](docs/RELEASE.md)

[长期产品建设与外部接入验收指标](docs/hybrid-acceptance.zh.md)

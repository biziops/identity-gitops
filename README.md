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
| Customer | Product | Deployment receipt |
| --- | --- | --- |
| RE8CH | Identity | [![identity-auth](https://biziops.github.io/identity-gitops/customer-status/re8ch-identity-auth-deployment.svg)](https://github.com/biziops/identity-gitops/actions/runs/48908387281) [![identity-data](https://biziops.github.io/identity-gitops/customer-status/re8ch-identity-data-deployment.svg)](https://github.com/biziops/identity-gitops/actions/runs/49017738941) |
| RE8CH | Billing | [![billing](https://biziops.github.io/identity-gitops/customer-status/re8ch-billing-deployment.svg)](https://github.com/biziops/identity-gitops/actions/runs/49017497480) [![payments](https://biziops.github.io/identity-gitops/customer-status/re8ch-payments-deployment.svg)](https://github.com/biziops/identity-gitops/actions/runs/48977982009) |
| RE8CH | Bifurcate | [![metering](https://biziops.github.io/identity-gitops/customer-status/re8ch-metering-deployment.svg)](https://github.com/biziops/identity-gitops/actions/runs/48974242629) |
<!-- customer-deployments:end -->

The status badges above track contract checks on main. Each deployment badge shows one service's receipt date and its last published runtime snapshot, and links to that delivery run; it is not live monitoring. See [customer snapshots](customers/customers.json) for historical observations and [live acceptance](operations/live/README.md) for business verification.

[Data boundary](docs/SUPPLIER-BOUNDARY.md) · [API inventory](api/contracts.json) · [Domain ownership](docs/DOMAIN-OWNERSHIP.md) · [Bifurcate checks](hotcheck/bifurcate.arazzo.yaml)

[Release guide](docs/RELEASE.md)

[长期产品建设与外部接入验收指标](docs/hybrid-acceptance.zh.md)

# Private metrics · 客户观测接入

Use one scraper per signal and destination. These files are examples only.
No credentials, remote destinations or running collectors are provisioned by copying them.

| Files | Run the scraper here | Signals |
| --- | --- | --- |
| metrics-bifurcate-vmagent.yaml, metrics-bifurcate-otel.yaml | Inside the customer cluster | Collector readiness and pending events on /metrics/health |
| metrics-biziops-vmagent.yaml, metrics-biziops-otel.yaml | On the customer operator host | HOT CHECK business results, age and available durations on loopback /metrics |

The pending count is a queue depth across channels, not a billable quantity.
Poll delivery and business acceptance separately. Never send tenant detail metrics to public endpoints.

## Copy a single example

An authorized cluster operator can extract one key and give **only that file** to the monitoring administrator.
Do not share the entire ConfigMap or grant a monitoring device cluster credentials.
The API reads the full ConfigMap even when kubectl displays a single key.

```sh
kubectl -n observability-ai get configmap birfucate-metering -o go-template='{{index .data "metrics-bifurcate-vmagent.yaml"}}' > scrape.yaml
test -s scrape.yaml && vmagent -promscrape.config=scrape.yaml -promscrape.config.dryRun
```

For OpenTelemetry Collector Contrib extract the matching otel.yaml example.
Set BIZIOPS_OTLP_ENDPOINT to an approved HTTPS base URL. Supply BIZIOPS_OTLP_AUTHORIZATION
as a complete authorization header from the customer's secret store. Run
`otelcol-contrib validate --config=scrape.yaml` on the extracted OpenTelemetry configuration.
For vmagent configure a customer-specific authenticated HTTPS remote-write URL separately.

## Remote access · 外部设备接入

Keep scraping inside the trusted network. Use a private, authenticated outbound
OTLP or remote-write connection to the approved receiver, with certificate verification.
Restrict scraping to authorized workloads with network policy. Service DNS requires cluster DNS.
Keep the operator listener on 127.0.0.1. A scraper Pod's loopback points at the Pod itself.
For temporary operator access, use an authorized SSH tunnel bound to local loopback only.

集群内采集器用 Bifurcate 示例，只抓取健康指标。biziops 示例在客户运维主机本机运行，
读取最近一次业务验收结果。队列深度涵盖不同通道，不能据此推算应收金额。
客户管理员只分发所需配置片段。若委托外部监控，优先由客户内网采集后通过认证的加密连接
主动推送，按客户隔离接收权限。不要公开服务端口、转发租户明细或把凭据写入 ConfigMap。

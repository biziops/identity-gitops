# Private HOT CHECK metrics

The customer operator exports the latest Identity, Preferences, Billing and Bifurcate acceptance outcomes on `http://127.0.0.1:9787/metrics`. These signals describe the last business checks. Read the independent deployment observations for Kubernetes status. The Bifurcate collector exposes its collection pipeline separately on port 9791.

## Installation on a trusted operator host

Requires Linux with systemd credentials, Python 3.11+, local PostgreSQL peer authentication and the existing [operator](../live/README.md). The database map in metrics.py must match the customer installation. Review that port 9787 and the group name are available. Run as root from this directory.

```sh
getent group biziops-observability >/dev/null || groupadd --system biziops-observability
install -o root -g root -m 0600 metrics.py /etc/biziops-live/metrics.py
install -o root -g root -m 0644 biziops-snapshot.service biziops-snapshot.timer biziops-metrics.service /etc/systemd/system/
systemctl daemon-reload
systemctl start biziops-snapshot.service
systemctl enable --now biziops-snapshot.timer biziops-metrics.service
systemctl restart biziops-metrics.service
curl --fail http://127.0.0.1:9787/metrics
```

The timer runs a fixed read-only SQL projection as the local postgres OS account every 30 seconds. That account has elevated database privileges. Keep the script root-owned and restrict operator access. The service uses Unix sockets only. A separate dynamic user serves the projected snapshot without database access. Local host users can read the HTTP endpoint. Keep it on loopback, never expose it through a public route. The snapshot lives in /run, without raw receipts, user identifiers, balances, absolute event timestamps or arbitrary labels. The endpoint returns HTTP 503 for snapshots older than two minutes.

## Connect a monitoring system

Run a scraper on the same host, or forward loopback port 9787 to an authorized monitoring host via a private operator tunnel. Keep the forwarded port on 127.0.0.1. Choose one scraper per destination to avoid duplicate samples.

* [VictoriaMetrics vmagent](https://docs.victoriametrics.com/victoriametrics/vmagent/) and Prometheus accept [vmagent.yaml](vmagent.yaml). Validate it with `vmagent -promscrape.config=vmagent.yaml -promscrape.config.dryRun` and configure a customer-managed TLS remote-write destination. Scope the credentials to the customer.
* [OpenTelemetry Collector Contrib](https://github.com/open-telemetry/opentelemetry-collector-contrib/tree/main/receiver/prometheusreceiver) accepts [otel-collector.yaml](otel-collector.yaml). Supply `BIZIOPS_OTLP_ENDPOINT` (HTTPS base URL, the exporter appends /v1/metrics) and `BIZIOPS_OTLP_AUTHORIZATION` (complete Authorization header value) through the customer's protected environment. Validate with `otelcol-contrib validate --config=otel-collector.yaml`. No remote destination is enabled by the operator installation.

## Alerting

Use `up{job="biziops-hotcheck"} == 0` to detect scrape failures and `biziops_hotcheck_read_success == 0` to detect a missing or unreadable event for one component. A read failure omits that component's outcome gauges. `biziops_hotcheck_accepted == 0` includes in-progress checks, so pair it with `biziops_hotcheck_pending == 0` on the same labels for terminal failures. `biziops_hotcheck_restored == 1` signals acceptance after recovery. The age of a check is independent of the age of its metrics snapshot. Set age thresholds per customer's release or verification cadence. Duration appears only for successful events with recorded native execution time.

To stop exporting, run `systemctl disable --now biziops-metrics.service biziops-snapshot.timer`. This leaves the ledger and verification records intact.

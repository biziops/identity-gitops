"""Embed customer scrape examples in one existing ConfigMap without reformatting workloads."""
import argparse
import copy
from pathlib import Path
from textwrap import indent

import yaml

HERE = Path(__file__).resolve().parent
TARGET = HERE.parents[2] / "clusters/re8ch/metering-runtime.yaml"
NAME = "birfucate-metering"
BEGIN = "  # BEGIN managed scrape references\n"
END = "  # END managed scrape references\n"


def examples(service):
    spec = service["spec"]
    if spec.get("type", "ClusterIP") != "ClusterIP":
        raise ValueError("expected private Service")
    port, = [entry["port"] for entry in spec["ports"] if entry["name"] == "metrics"]
    endpoint = f'{NAME}.{service["metadata"]["namespace"]}.svc:{port}'
    operator = (HERE.parent / "vmagent.yaml").read_text()
    otel = (HERE.parent / "otel-collector.yaml").read_text()
    receiver = yaml.safe_load(otel)
    if receiver["receivers"]["prometheus/biziops"]["config"] != yaml.safe_load(operator):
        raise ValueError("inconsistent operator targets")
    cluster = yaml.safe_load(operator)
    job, = cluster["scrape_configs"]
    job.update(job_name="bifurcate-health", metrics_path="/metrics/health",
               follow_redirects=False, static_configs=[{"targets": [endpoint]}])
    receiver["receivers"]["prometheus/biziops"]["config"] = cluster
    return {
        "metrics-README.md": (HERE / "README.md").read_text(),
        "metrics-bifurcate-vmagent.yaml": yaml.safe_dump(cluster, sort_keys=False),
        "metrics-bifurcate-otel.yaml": yaml.safe_dump(receiver, sort_keys=False),
        "metrics-biziops-vmagent.yaml": operator,
        "metrics-biziops-otel.yaml": otel,
    }


def render(text):
    if text.count(BEGIN) != text.count(END) or text.count(BEGIN) > 1:
        raise ValueError("malformed scrape reference block")
    docs = list(yaml.safe_load_all(text))
    index, = [i for i, d in enumerate(docs) if d and d["kind"] == "ConfigMap" and d["metadata"]["name"] == NAME]
    cm = docs[index]
    svc, = [d for d in docs if d and d["kind"] == "Service" and d["metadata"]["name"] == NAME
            and d["metadata"]["namespace"] == cm["metadata"]["namespace"]]
    data = examples(svc)
    if BEGIN in text:
        before, rest = text.split(BEGIN)
        _, after = rest.split(END)
        text = before + after
    node = list(yaml.compose_all(text))[index]
    mapping, = [v for k, v in node.value if k.value == "data"]
    if mapping.flow_style or any(k.value in data for k, _ in mapping.value):
        raise ValueError("expected block mapping without unmanaged scrape references")
    pos = mapping.start_mark.index - mapping.start_mark.column
    payload = "".join(f"  {key}: |\n" + indent(value.rstrip() + "\n", "    ") for key, value in data.items())
    output = text[:pos] + BEGIN + payload + END + text[pos:]
    expected = copy.deepcopy(docs)
    expected[index]["data"].update(data)
    if list(yaml.safe_load_all(output)) != expected or sum(
            len(s.encode()) for s in expected[index]["data"].values()) > 1048576:
        raise ValueError("unexpected payload change or oversized ConfigMap")
    return output


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--write", action="store_true", help="Refresh the local source manifest")
    args = parser.parse_args()
    source = TARGET.read_text()
    rendered = render(source)
    if source != rendered:
        if not args.write:
            raise SystemExit("Run python3 operations/observability/cluster/embed.py --write and recompile the release")
        TARGET.write_text(rendered)

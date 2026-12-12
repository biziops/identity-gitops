"""Check the native Billing runner fails closed on invalid or divergent traces."""
import importlib
import json
from pathlib import Path

import pytest


ROOT = Path(__file__).resolve().parents[1]


@pytest.fixture
def benchmark(monkeypatch):
    monkeypatch.syspath_prepend(str(ROOT / "operations/billing-acceptance"))
    runner = importlib.import_module("benchmark_billing")
    trace = json.loads((ROOT / "formal/assurance/traces.json").read_text())["billing"]
    return runner, trace


def test_complete_trace_required(benchmark):
    runner, trace = benchmark
    runner.validate_trace(trace)
    with pytest.raises(RuntimeError, match="incomplete"):
        runner.validate_trace(trace[:-1])
    trace[1]["amount"] = True
    with pytest.raises(RuntimeError, match="invalid"):
        runner.validate_trace(trace)


def test_observed_positions_must_match_even_if_balanced(benchmark):
    runner, trace = benchmark
    step = trace[1]
    runner.compare(step, 9000, 876, 112, 12)
    with pytest.raises(RuntimeError, match="differs"):
        runner.compare(step, 9001, 875, 112, 12)
    with pytest.raises(RuntimeError, match="negative"):
        runner.compare(step, 9000, 876, -1, 125)

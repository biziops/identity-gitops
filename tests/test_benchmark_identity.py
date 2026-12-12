"""Prevent a failed refresh, a changed subject or partial cleanup passing assurance."""
import importlib
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock

import pytest


TRACE = [{"op": op, "allowed": allowed} for op, allowed in
         (("login", True), ("refresh", True), ("revoke", True), ("refresh", False))]


@pytest.fixture
def probe(monkeypatch):
    root = Path(__file__).resolve().parents[1]
    monkeypatch.syspath_prepend(str(root / "operations/billing-acceptance"))
    module = importlib.import_module("benchmark_identity")
    subject = SimpleNamespace(
        start=Mock(), cleanup=Mock(return_value={"account_deleted": True}),
        url="https://example.invalid", anon="anon", token="first", refresh="old", user="owner")
    monkeypatch.setattr(module, "Identity", lambda profile: subject)
    replies = [
        (200, {"access_token": "second", "refresh_token": "new"}),
        (200, {"id": "owner"}),
        (204, {}),
        (400, {"error_code": "refresh_token_not_found"}),
    ]
    monkeypatch.setattr(module, "request", Mock(side_effect=replies))
    return module, subject, replies


def test_rotated_session_revoked(probe):
    module, subject, _ = probe
    assert module.run({}, TRACE) == {"identity": TRACE, "cleanup_verified": True}
    assert module.request.call_args_list[2].kwargs["headers"]["Authorization"] == "Bearer second"
    assert module.request.call_args.args[2] == {"refresh_token": "new"}
    subject.cleanup.assert_called_once()


@pytest.mark.parametrize("failure", ["subject", "outage", "wrong-denial", "replay", "cleanup"])
def test_failure_closed(probe, failure):
    module, subject, replies = probe
    if failure == "subject":
        replies[1] = 200, {"id": "different"}
    elif failure == "outage":
        replies[3] = 503, {}
    elif failure == "wrong-denial":
        replies[3] = 401, {"error_code": "invalid_apikey"}
    elif failure == "replay":
        replies[3:] = replies[:2]
    else:
        subject.cleanup.return_value = {"account_deleted": False}
    with pytest.raises(RuntimeError):
        module.run({}, TRACE)
    subject.cleanup.assert_called_once()


def test_incomplete_trace_does_not_start(probe):
    module, subject, _ = probe
    with pytest.raises(ValueError):
        module.run({}, TRACE[:-1])
    subject.start.assert_not_called()

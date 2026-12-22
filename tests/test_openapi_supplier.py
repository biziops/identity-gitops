import runpy
from pathlib import Path

import pytest

compile_revision = runpy.run_path(str(Path(__file__).resolve().parents[1] /
    "operations/catalog-openapi/revision.py"))["compile_revision"]
origin = "https://demo.service.re8ch.com"


def revision(doc):
    return compile_revision(doc, "tool://demo/probe", origin, ["probe.read"])


@pytest.fixture
def doc():
    op = {"operationId": "ping", "x-re8ch-scopes": ["probe.read"], "responses": {"200": {"description": "OK"}}}
    post = dict(op, operationId="check", requestBody={"content": {"application/json": {
        "schema": {"type": "object", "additionalProperties": False}}}})
    return {"openapi": "3.1.0", "servers": [{"url": origin}], "security": [{"auth": []}],
            "components": {"securitySchemes": {"auth": {"type": "http", "scheme": "bearer"}}},
            "paths": {"/v1/test": {"get": op, "post": post}}}


def test_publication(doc):
    result = revision(doc)
    assert result["provider"]["openapi"] == doc
    assert [t["name"] for t in result["tools"]] == ["oas_check", "oas_ping"]
    assert all(t["inputSchema"] == {"type": "object", "additionalProperties": False} for t in result["tools"])


@pytest.mark.parametrize("bad", [{"operationId": "check"}, {"x-re8ch-scopes": ["probe.write"]},
                                 {"security": []}, {"servers": []}, {"parameters": []}, {"requestBody": {}}])
def test_reject_operation(doc, bad):
    doc["paths"]["/v1/test"]["get"].update(bad)
    with pytest.raises(ValueError):
        revision(doc)


def test_reject_external_reference(doc):
    body = doc["paths"]["/v1/test"]["post"]["requestBody"]
    body["content"]["application/json"]["schema"]["$ref"] = "https://example.org"
    with pytest.raises(ValueError):
        revision(doc)


def test_reject_wrong_origin(doc):
    doc["servers"][0]["url"] = "https://other.service.re8ch.com"
    with pytest.raises(ValueError):
        revision(doc)

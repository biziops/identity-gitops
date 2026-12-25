"""Initial Siren delivery. No caller-selected endpoint, keys or mutable targets."""
import base64
import http.client
import json
import os
import ssl
import sys
import time
from urllib.parse import urlsplit, urlencode

SERVER = "https://kube-api.service.re8ch.com"
AUD = "https://kube-api.re8ch.com/release-executor-identity-access"
TARGETS = {
    "siren-stripe-live": ("b51ac3f9-f59b-4cf7-802b-1a584061d80e", "342161121",
                          ("STRIPE_RESTRICTED_KEY", "STRIPE_SIGNING_SECRET", "USAGE_STRIPE_SIGNING_SECRET")),
    "siren-paypal-live": ("e04d3cfb-3b50-4bbb-a893-9cd1fee905e7", "342161090",
                          ("PAYPAL_CLIENT_ID", "PAYPAL_CLIENT_SECRET")),
}
META = "application/json;as=PartialObjectMetadata;g=meta.k8s.io;v=v1"


def oidc():
    url = urlsplit(os.environ["ACTIONS_ID_TOKEN_REQUEST_URL"])
    if url.scheme != "https" or not url.hostname.endswith(".actions.githubusercontent.com"):
        raise ValueError()
    conn = http.client.HTTPSConnection(url.hostname, timeout=10)
    try:
        conn.request("GET", url.path + "?" + url.query + "&" + urlencode({"audience": AUD}),
                     headers={"Authorization": "Bearer " + os.environ["ACTIONS_ID_TOKEN_REQUEST_TOKEN"]})
        with conn.getresponse() as r:
            if r.status != 200:
                raise RuntimeError()
            return json.loads(r.read(65536))["value"]
    finally:
        conn.close()


def call(token, path, body, patch=False):
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    ctx.load_verify_locations(cadata=os.environ["KUBE_API_CA_PEM"])
    conn = http.client.HTTPSConnection(urlsplit(SERVER).hostname, context=ctx, timeout=12)
    headers = {"Authorization": "Bearer " + token,
               "Accept": META if patch else "application/json",
               "Content-Type": "application/json-patch+json" if patch else "application/json"}
    try:
        conn.request("PATCH" if patch else "POST", path, json.dumps(body).encode(), headers)
        with conn.getresponse() as r:
            if patch:
                return r.status  # Never consume Secret responses, including errors.
            if r.status not in (200, 201):
                raise RuntimeError()
            return json.loads(r.read(65536))["status"]
    finally:
        conn.close()


def authorized(token, target):
    status = call(token, "/apis/authorization.k8s.io/v1/selfsubjectaccessreviews",
                  {"kind": "SelfSubjectAccessReview", "apiVersion": "authorization.k8s.io/v1",
                   "spec": {"resourceAttributes": {"namespace": "payments", "resource": "secrets",
                                                   "verb": "patch", "name": target}}})
    return status.get("allowed") is True


def payload(target, preview):
    uid, rv, keys = TARGETS[target]
    data = {}
    for key in keys:
        value = "preview" if preview else os.environ["SIREN_" + key]
        if not 1 <= len(value) <= 4096 or not value.isascii() or not value.isprintable() or value.strip() != value:
            raise ValueError()
        if not preview and key.startswith("STRIPE_RESTRICTED") and not value.startswith("rk_live_"):
            raise ValueError()
        if not preview and key.endswith("SIGNING_SECRET") and not value.startswith("whsec_"):
            raise ValueError()
        data[key] = base64.b64encode(value.encode()).decode()
    return [{"op": "test", "path": "/metadata/uid", "value": uid},
            {"op": "test", "path": "/metadata/resourceVersion", "value": rv},
            {"op": "add", "path": "/data", "value": data}]


def deliver():
    run = os.environ["GITHUB_RUN_ID"]
    if not run.isdecimal() or os.environ["GITHUB_RUN_ATTEMPT"] != "1" or os.environ["KUBE_API_SERVER"] != SERVER:
        raise ValueError()
    writes = {name: payload(name, False) for name in TARGETS}
    if os.environ["SIREN_STRIPE_SIGNING_SECRET"] == os.environ["SIREN_USAGE_STRIPE_SIGNING_SECRET"]:
        raise ValueError()
    deadline = time.monotonic() + 660
    while time.monotonic() < deadline:
        token = oidc()
        user = call(token, "/apis/authentication.k8s.io/v1/selfsubjectreviews",
                    {"kind": "SelfSubjectReview", "apiVersion": "authentication.k8s.io/v1"})["userInfo"]
        if user["username"] != "github-actions:release-executor-identity-access:" + run or user["uid"] != run + ":1":
            raise ValueError()
        if all(authorized(token, name) for name in TARGETS):
            break
        time.sleep(15)
    else:
        raise TimeoutError()
    for preview in (True, False):
        for name in TARGETS:
            path = "/api/v1/namespaces/payments/secrets/" + name + "?fieldValidation=Strict&fieldManager=bounded-cloud-ssa-siren-payment-credentials"
            if preview:
                path += "&dryRun=All"
            status = call(token, path, payload(name, True) if preview else writes[name], True)
            print("preview" if preview else "apply", name, status, flush=True)
            if status != 200:
                raise RuntimeError()


if __name__ == "__main__":
    try:
        deliver()
    except Exception as exc:
        sys.exit("Siren delivery stopped; inspect target metadata before any retry: " + type(exc).__name__)

# User Hub workload grants

The private billing migration depends on catalog-installed-v1 and
catalog-collaboration-v1. Verify the supplier revision and the account
binding before installing the reviewed policy. The policy pin comes from
eighti-mailcheck-v1. It grants no general right to publish or read secrets.

POST to https://tools.service.re8ch.com/grants/request with the caller's
User Hub bearer token and a JSON object containing toolRef and scopes.
The endpoint accepts neither a tenant override nor a caller-supplied identity,
binding, target address, credential, or lifetime. It asks User Hub for
the current subject and active tenant. The existing signing service independently
verifies them. A successful response contains a short-lived accessToken,
bindingRef, scopes and expiresIn. Treat responses as private and do not log them.

The approved scope ceiling and eligible supplier registration are independent
decisions. The existing signed application owner approves an exact account and
workload subject in workload_approvals. Only an authorized invocation activates
a lease, scoped to that approved tool revision. Subsequent approval changes are
visible without restarts. The provider projection reads the live union of
requested scopes and is bounded by the original connection expiry. Issued JWTs
remain valid for at most five minutes. Disable the approval and remove any
lease in a single approved migration to revoke. Removing an installation also
stops projection and issuance. Prior native decisions stay on their original
path. Never apply the local fixtures to an existing tenant database.

Run bash verify.sh and python3 -B -m unittest test_gateway locally. Render
with python3 render.py. Preview the exact ConfigMap and Job through Re8ch,
wait for migration success, then preview and apply the separate gateway
ConfigMap, Deployment, Service and Exact HTTPRoute. Only the gateway reads
the two named authority files. No signing key or account credential is mounted.

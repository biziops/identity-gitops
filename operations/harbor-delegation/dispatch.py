"""Run inside the trusted Strata operator environment, never in a browser."""

import argparse
import hashlib
import json
import os
import time
from urllib.parse import urlencode
from uuid import UUID

ORIGIN = "https://registry.re8ch.com"
ISSUER = "https://db-rw.re8ch.com/auth/v1"
MEMBERS = "projects/31/members"


def require(condition):
    if not condition:
        raise ValueError("binding mismatch")


def native_client():
    require(os.environ.get("STORAGE_HARBOR_CALLER") == "operator")
    require(os.environ.get("STORAGE_HARBOR_URL") == ORIGIN)
    from harbor_access import operator_client  # installed Strata operator runtime

    origin, call = operator_client()
    require(origin == ORIGIN)
    return call


def check_identity(call, request):
    project = call("GET", "projects/31")
    require(
        project["project_id"] == 31
        and project["name"] == "re8ch"
        and project["metadata"]["public"] in ("false", False)
    )
    login = request["user"]
    rows = call(
        "GET", "users/search?" + urlencode({"username": login, "page_size": 100})
    )
    matches = [row for row in rows if row["username"] == login]
    require(len(matches) == 1)
    uid = matches[0]["user_id"]
    require(type(uid) is int and uid > 1)
    user = call("GET", f"users/{uid}")
    require(
        user["username"] == login
        and user["user_id"] == uid
        and user["sysadmin_flag"] is False
    )
    oidc = user["oidc_user_meta"]
    require(
        oidc["user_id"] == uid
        and oidc["subiss"] == str(UUID(request["applicant"])) + ISSUER
    )
    return uid


def existing(call, uid):
    matches = []
    for page in range(1, 101):
        rows = call("GET", f"{MEMBERS}?page={page}&page_size=100")
        require(isinstance(rows, list))
        matches.extend(
            row for row in rows if row["entity_type"] == "u" and row["entity_id"] == uid
        )
        if len(rows) < 100:
            require(len(matches) <= 1)
            return matches[0] if matches else None
    raise ValueError("incomplete membership inventory")


def authorize_creation(call, request, uid, binding):
    from bifurcate_provider import Grant, Scope, authorize

    permissions = call(
        "GET", "users/current/permissions?scope=%2Fproject%2F31&relative=true"
    )
    native = any(
        p.get("resource") == "member" and p.get("action") == "create"
        for p in permissions
    )
    require(native)
    scope = Scope(
        "harbor",
        "re8ch",
        binding,
        request["applicant"],
        ORIGIN + "/api/v2.0/" + MEMBERS,
    )
    body = {"role_id": 2, "member_user": {"user_id": uid}}
    mutation = [
        "POST",
        scope.target,
        request["id"],
        request["applicant"],
        request["user"],
        body,
    ]
    effect = hashlib.sha256(
        json.dumps(mutation, separators=(",", ":")).encode()
    ).hexdigest()
    grant = Grant(
        scope,
        "authorization",
        "createProjectMember",
        int(request["expires"]),
        True,
        effect,
    )
    authorize(
        scope,
        grant,
        "createProjectMember",
        now=int(time.time()),
        native=native,
        protected=False,
        effect=effect,
    )
    return body


def execute(dispatch, call, request_id, binding, read_only=False):
    request = dispatch(request_id, "readback" if read_only else "inspect")
    if not request:
        return "invalid"
    uid = check_identity(call, request)
    member = existing(call, uid)
    if not read_only:
        if not member:
            body = authorize_creation(call, request, uid, binding)
        # Commit the one-use claim before any network mutation.
        claim = dispatch(request_id, "claim")
        if not claim:
            return "invalid"
        require(claim == request)
        if member and member["role_id"] != 2:
            return dispatch(request_id, "conflict")["state"]
        if (
            not member
            and check_identity(call, claim) == uid
            and time.time() < claim["expires"]
        ):
            try:
                call("POST", MEMBERS, body)
            except Exception:
                # The provider may have committed despite losing its response.
                pass
    try:
        require(check_identity(call, request) == uid)
        row = existing(call, uid)
        require(
            row and row["role_id"] == 2 and type(row["id"]) is int and row["id"] > 0
        )
    except Exception:
        if read_only:
            return "unconfirmed"
        return dispatch(request_id, "unconfirmed")["state"]
    return dispatch(request_id, "verified", row["id"])["state"]


def main():
    import psycopg

    parser = argparse.ArgumentParser()
    parser.add_argument("--readback", type=UUID)
    args = parser.parse_args()
    binding = UUID(os.environ["RE8CH_HARBOR_BINDING_ID"])
    require(binding.int > 0)
    call = native_client()
    with psycopg.connect(service="biziops_harbor_dispatch", autocommit=True) as db:

        def dispatch(key, action, member=None):
            return db.execute(
                "select core.harbor_dispatch(%s,%s,%s)", (key, action, member)
            ).fetchone()[0]

        def run(key, read_only=False):
            try:
                print(key, execute(dispatch, call, key, binding, read_only), flush=True)
            except Exception:
                print(key, "check_status", flush=True)

        if args.readback:
            run(args.readback, True)
            return
        db.execute("listen re8ch_harbor_approved")
        # LISTEN first, then drain committed approvals after every reconnect.
        # Notification payloads are wakeups only, never authorization.
        for key in dispatch(None, "queue"):
            run(UUID(key))
        for _ in db.notifies():
            for key in dispatch(None, "queue"):
                run(UUID(key))


if __name__ == "__main__":
    try:
        main()
    except Exception:
        raise SystemExit("provider unavailable; verify managed bindings") from None

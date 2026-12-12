"""Compare the Lean session trace with a disposable ordinary account on a live IdP."""
import argparse
import json
from pathlib import Path
import resource

from native_fixture import Identity, request


def run(profile, trace):
    if not __debug__:
        raise RuntimeError("native fixture requires assertions")
    if ([step["op"] for step in trace] != ["login", "refresh", "revoke", "refresh"]
            or any(type(step["allowed"]) is not bool for step in trace)):
        raise ValueError("incomplete or unsupported identity trace")

    identity = Identity(profile)
    actual = []
    try:
        identity.start()  # Verifies password grant, authenticated role, sub and GET /user.
        actual.append({"op": "login", "allowed": True})
        for step in trace[1:]:
            headers = {"apikey": identity.anon}
            if step["op"] == "refresh":
                status, session = request(
                    "POST", identity.url + "/token?grant_type=refresh_token",
                    {"refresh_token": identity.refresh}, headers)
                if status == 200:
                    identity.token = session["access_token"]
                    identity.refresh = session["refresh_token"]
                    headers["Authorization"] = "Bearer " + identity.token
                    code, user = request("GET", identity.url + "/user", headers=headers)
                    if code != 200 or user.get("id") != identity.user or not identity.refresh:
                        raise RuntimeError("refresh lost subject or session")
                elif status not in (400, 401) or session.get("error_code") not in (
                        "refresh_token_not_found", "refresh_token_already_used",
                        "session_not_found"):
                    raise RuntimeError("unexpected refresh result: " + str(status))
                actual.append({"op": "refresh", "allowed": status == 200})
            else:
                headers["Authorization"] = "Bearer " + identity.token
                status, _ = request("POST", identity.url + "/logout?scope=global", headers=headers)
                if status != 204:
                    raise RuntimeError("global logout failed")
                # Skip duplicate logout in cleanup. Still test the last refresh token.
                identity.token = None
                actual.append({"op": "revoke", "allowed": True})
        if actual != trace:
            raise RuntimeError("identity behavior differs from the Lean trace")
    finally:
        cleanup = identity.cleanup()
        if not cleanup.get("account_deleted") or not all(cleanup.values()):
            raise RuntimeError("identity cleanup failed")
    return {"identity": actual, "cleanup_verified": True}


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--profile", type=Path, required=True)
    parser.add_argument("--traces", type=Path, required=True)
    args = parser.parse_args()
    resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
    print(json.dumps(run(json.loads(args.profile.read_text()),
                         json.loads(args.traces.read_text())["identity"])))

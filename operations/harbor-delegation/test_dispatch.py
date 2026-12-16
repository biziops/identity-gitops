from pathlib import Path
import importlib.util
import time
import sys
import types
from uuid import uuid4
import pytest

spec = importlib.util.spec_from_file_location(
    "harbor_dispatch", Path(__file__).with_name("dispatch.py")
)
d = importlib.util.module_from_spec(spec)
spec.loader.exec_module(d)


class Fixture:
    def __init__(self):
        self.actor = str(uuid4())
        self.id = uuid4()
        self.uid = 7
        self.state = "approved"
        self.can_create = True
        self.rows = []
        self.writes = []
        self.lost = False
        self.subject = self.actor + d.ISSUER
        self.expires = time.time() + 300

    def dispatch(self, key, action, member=None):
        assert key == self.id
        if action in ("inspect", "claim", "readback"):
            if action != "readback":
                assert self.state == "approved"
            if action == "claim":
                self.state = "executing"
            return dict(
                id=str(self.id),
                user="test-user",
                applicant=self.actor,
                expires=self.expires,
            )
        self.state = action
        return dict(state=action)

    def call(self, method, path, payload=None):
        if method == "GET":
            if path == "users/current/permissions?scope=%2Fproject%2F31&relative=true":
                return (
                    [dict(resource="member", action="create")]
                    if self.can_create
                    else []
                )
            if path == "projects/31":
                return dict(project_id=31, name="re8ch", metadata={"public": "false"})
            if path == "users/search?username=test-user&page_size=100":
                return [dict(user_id=7, username="test-user")]
            if path == "users/7":
                return dict(
                    username="test-user",
                    user_id=7,
                    sysadmin_flag=False,
                    oidc_user_meta=dict(user_id=7, subiss=self.subject),
                )
            assert path == "projects/31/members?page=1&page_size=100"
            return self.rows
        assert method == "POST" and path == "projects/31/members"
        assert payload == {"role_id": 2, "member_user": {"user_id": 7}}
        self.writes.append(payload)
        if not self.lost:
            self.rows.append(dict(id=42, role_id=2, entity_type="u", entity_id=7))
        raise TimeoutError()

    def run(self, read_only=False):
        return d.execute(self.dispatch, self.call, self.id, uuid4(), read_only)


def test_lost_response_verified_without_retry():
    f = Fixture()
    assert f.run() == "verified"
    assert len(f.writes) == 1


def test_no_write_on_uncertain_readback():
    f = Fixture()
    f.lost = True
    assert f.run() == f.run(True) == "unconfirmed"
    assert len(f.writes) == 1


@pytest.mark.parametrize(
    "role,expected", [(1, "conflict"), (2, "verified"), (3, "conflict")]
)
def test_preserve_role(role, expected):
    f = Fixture()
    f.rows = [dict(id=9, entity_type="u", entity_id=7, role_id=role)]
    assert f.run() == expected and not f.writes


def test_mismatched_native_subject():
    f = Fixture()
    f.subject = str(uuid4()) + d.ISSUER
    with pytest.raises(ValueError):
        f.run()
    assert f.state == "approved" and not f.writes


@pytest.fixture(autouse=True)
def provider(monkeypatch):
    if importlib.util.find_spec("bifurcate_provider") is None:
        # Unit-only double. Production imports the installed policy and fails closed.
        def authorize(scope, grant, operation, **kw):
            assert operation == "createProjectMember" and kw["native"] is True
            assert grant[0] == scope and grant[-1] == kw["effect"]
            assert (
                scope.target
                == "https://registry.re8ch.com/api/v2.0/projects/31/members"
            )

        monkeypatch.setitem(
            sys.modules,
            "bifurcate_provider",
            types.SimpleNamespace(
                Grant=lambda *args: args,
                Scope=lambda *args: types.SimpleNamespace(target=args[-1]),
                authorize=authorize,
            ),
        )


def test_no_native_authority():
    f = Fixture()
    f.can_create = False
    with pytest.raises(ValueError):
        f.run()
    assert not f.writes and f.state == "approved"


def test_postgres_to_provider_and_receipt():
    import os

    if os.getenv("HARBOR_TEST_PRIVATE_CLUSTER") != "yes":
        pytest.skip("requires disposable PostgreSQL from check.sh")
    import psycopg
    import json

    f = Fixture()
    with psycopg.connect(autocommit=True) as db:

        def sql(text, params=()):
            return db.execute(text, params).fetchone()[0]

        db.execute("update core.organization_members set status='active'")
        db.execute("set test.tenant='re8ch'")
        db.execute("set test.aal='aal2'")
        db.execute("create role test_provider")
        db.execute("grant usage on schema core to test_provider")
        db.execute(
            "grant execute on function core.harbor_dispatch(uuid,text,bigint) to test_provider"
        )
        db.execute("set role authenticated")

        def login(n):
            actor = f"00000000-0000-4000-8000-{n:012d}"
            sql(
                "select set_config('request.jwt.claims',%s,false)",
                (json.dumps(dict(sub=actor, role="authenticated")),),
            )
            return actor

        f.subject = login(3) + d.ISSUER
        record = sql("select api.harbor_membership('request','test-user')")
        login(2)
        assert (
            sql("select api.harbor_membership('approve',null,%s)", (record["id"],))[
                "state"
            ]
            == "approved"
        )
        db.execute("set role test_provider")

        def dispatch(key, action, member=None):
            return sql("select core.harbor_dispatch(%s,%s,%s)", (key, action, member))

        assert dispatch(None, "queue") == [record["id"]]
        assert d.execute(dispatch, f.call, record["id"], uuid4()) == "verified"
        assert len(f.writes) == 1 and dispatch(None, "queue") == []
        db.execute("set role authenticated")
        login(3)
        receipt = sql("select api.harbor_membership('mine')")
        assert receipt["state"] == "verified" and receipt["member_id"] == 42
        assert (
            receipt["id"] == record["id"]
            and receipt["reviewer"] != receipt["applicant"]
        )

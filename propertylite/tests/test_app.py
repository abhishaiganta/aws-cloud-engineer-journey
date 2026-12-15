"""PropertyLite tests. Run from propertylite/:  python -m pytest -q

CSV mode covers the public contract. The DB-mode tests swap in a fake
connection so we can check the SQL is parameterized and LIMITed without a
real MySQL server.
"""
import decimal
import os
import sys

import pytest

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, ROOT)
os.environ.pop("DB_HOST", None)
os.environ["PROPERTY_DATA_PATH"] = os.path.join(ROOT, "rets_property_sample.csv")

import app as appmod  # noqa: E402

EXPECTED_KEYS = set(appmod.COLUMNS)


@pytest.fixture
def client():
    appmod.app.config.update(TESTING=True)
    return appmod.app.test_client()


def test_health(client):
    r = client.get("/health")
    assert r.status_code == 200
    body = r.get_json()
    assert body["status"] == "ok"
    assert body["version"] == appmod.VERSION
    assert "commit" in body


def test_ready_csv(client):
    r = client.get("/ready")
    assert r.status_code == 200
    assert r.get_json() == {"status": "ready", "source": "csv"}


def test_list_all(client):
    r = client.get("/properties")
    assert r.status_code == 200
    rows = r.get_json()
    assert len(rows) == 3
    for row in rows:
        assert set(row) == EXPECTED_KEYS
        assert all(isinstance(v, str) for v in row.values())


def test_city_filter_case_insensitive(client):
    rows = client.get("/properties?city=sACRAMENTO").get_json()
    assert {r["L_ListingID"] for r in rows} == {"R100234", "R100236"}


def test_city_filter_no_match(client):
    assert client.get("/properties?city=Nowhere").get_json() == []


def test_get_by_id(client):
    r = client.get("/properties/R100235")
    assert r.status_code == 200
    assert r.get_json()["L_City"] == "Fresno"


def test_404(client):
    r = client.get("/properties/DOESNOTEXIST")
    assert r.status_code == 404
    assert r.get_json() == {"error": "not found"}


# ---------------------------------------------------------------- DB mode ---

class FakeCursor:
    def __init__(self, log, rows):
        self.log, self.rows = log, rows

    def __enter__(self):
        return self

    def __exit__(self, *a):
        return False

    def execute(self, sql, params):
        self.log.append((sql, list(params)))

    def fetchall(self):
        return self.rows


class FakeConn:
    def __init__(self, rows):
        self.log, self.rows = [], rows

    def cursor(self):
        return FakeCursor(self.log, self.rows)

    def ping(self, reconnect=True):
        pass


@pytest.fixture
def db(monkeypatch):
    row = {
        "L_ListingID": "R100001", "L_City": "Fresno", "L_Keyword2": 3,
        "LM_Dec_3": decimal.Decimal("2.0"), "LM_Int2_3": 1450,
        "L_SystemPrice": 450000, "L_Status": None,
    }
    fake = FakeConn([row])
    monkeypatch.setattr(appmod, "DB_HOST", "db.example.internal")
    monkeypatch.setattr(appmod, "_connect", lambda password=None: fake)
    monkeypatch.setattr(appmod._local, "conn", None, raising=False)
    return fake


def test_db_get_by_id_parameterized(client, db):
    r = client.get("/properties/R100001")
    assert r.status_code == 200
    assert r.get_json() == {
        "L_ListingID": "R100001", "L_City": "Fresno", "L_Keyword2": "3",
        "LM_Dec_3": "2.0", "LM_Int2_3": "1450", "L_SystemPrice": "450000",
        "L_Status": "",
    }
    sql, params = db.log[-1]
    assert "WHERE L_ListingID = %s" in sql and sql.endswith("LIMIT %s")
    assert params == ["R100001", 1]
    assert "R100001" not in sql  # value is a bound parameter, never string-formatted


def test_db_city_filter_limit(client, db):
    client.get("/properties?city=Fresno")
    sql, params = db.log[-1]
    assert "WHERE L_City = %s" in sql
    assert params == ["Fresno", 50]


def test_db_injection_attempt_is_just_a_value(client, db):
    client.get("/properties?city=x' OR '1'='1")
    sql, params = db.log[-1]
    assert "OR" not in sql and params[0] == "x' OR '1'='1"


def test_db_down_returns_503(client, monkeypatch):
    monkeypatch.setattr(appmod, "DB_HOST", "db.example.internal")
    monkeypatch.setattr(appmod._local, "conn", None, raising=False)

    def boom(password=None):
        raise OSError("no route")

    monkeypatch.setattr(appmod, "_connect", boom)
    assert client.get("/properties").status_code == 503
    assert client.get("/ready").status_code == 503
    assert client.get("/health").status_code == 200  # health stays DB-free


def _denied():
    return OSError(appmod.ACCESS_DENIED, "Access denied for user 'admin'")


def test_access_denied_tries_current_then_pending(client, monkeypatch):
    """Mid-rotation the DB already has the new password but AWSCURRENT still
    holds the old one: the app must fall through to AWSPENDING."""
    monkeypatch.setattr(appmod, "DB_HOST", "db.example.internal")
    monkeypatch.setattr(appmod._local, "conn", None, raising=False)
    monkeypatch.setitem(appmod._password, "value", "old")
    good = FakeConn([{"L_ListingID": "R100001"}])
    tried = []

    def connect(password=None):
        pw = appmod._password["value"] if password is None else password
        tried.append(pw)
        if pw != "pending-new":
            raise _denied()
        return good

    monkeypatch.setattr(appmod, "_connect", connect)
    monkeypatch.setattr(appmod, "_candidate_passwords", lambda: ["old", "pending-new"])
    r = client.get("/properties/R100001")
    assert r.status_code == 200
    assert tried == ["old", "pending-new"]  # the stale one is not retried
    assert appmod._password["value"] == "pending-new"


def test_access_denied_with_no_working_password_is_503(client, monkeypatch):
    monkeypatch.setattr(appmod, "DB_HOST", "db.example.internal")
    monkeypatch.setattr(appmod._local, "conn", None, raising=False)
    monkeypatch.setitem(appmod._password, "value", "old")

    def connect(password=None):
        raise _denied()

    monkeypatch.setattr(appmod, "_connect", connect)
    monkeypatch.setattr(appmod, "_candidate_passwords", lambda: ["also-wrong"])
    assert client.get("/properties").status_code == 503


def test_other_db_errors_do_not_read_the_secret(client, monkeypatch):
    monkeypatch.setattr(appmod, "DB_HOST", "db.example.internal")
    monkeypatch.setattr(appmod._local, "conn", None, raising=False)
    called = []
    monkeypatch.setattr(appmod, "_candidate_passwords", lambda: called.append(1) or [])

    def connect(password=None):
        raise OSError(2003, "Can't connect")

    monkeypatch.setattr(appmod, "_connect", connect)
    assert client.get("/properties").status_code == 503
    assert called == []

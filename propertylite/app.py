"""PropertyLite: a tiny read-only listings API.

Data source is picked at startup:
  * DB_HOST set   -> MySQL (RDS) via PyMySQL, parameterized queries, LIMIT 50
  * DB_HOST unset -> the bundled CSV (local dev and the pytest suite)

Every value is returned as a string so the JSON shape is identical to the
CSV-era API from Weeks 0, 3 and 9.
"""
import csv
import json
import logging
import os
import threading
import time

from flask import Flask, jsonify, request

VERSION = "2.5"
COMMIT = os.environ.get("GIT_SHA", "local")[:7]

# The seven columns the API has always exposed (see the field glossary in the README).
COLUMNS = (
    "L_ListingID",   # listing id
    "L_City",        # city
    "L_Keyword2",    # bedrooms
    "LM_Dec_3",      # bathrooms
    "LM_Int2_3",     # square feet
    "L_SystemPrice", # price
    "L_Status",      # status
)
MAX_ROWS = 50

DATA_PATH = os.environ.get("PROPERTY_DATA_PATH", "rets_property_sample.csv")
DB_HOST = os.environ.get("DB_HOST")
DB_PORT = int(os.environ.get("DB_PORT", "3306"))
DB_NAME = os.environ.get("DB_NAME", "training_data")
DB_USER = os.environ.get("DB_USER", "admin")
DB_TABLE = os.environ.get("DB_TABLE", "rets_property")
# RDS CA bundle baked into the image so the connection is TLS with cert checks.
DB_SSL_CA = os.environ.get("DB_SSL_CA", "/app/rds-global-bundle.pem")
# ARN (not the value) of the RDS-managed secret. Used only to re-read the
# password after a rotation; see _refresh_password().
DB_SECRET_ARN = os.environ.get("DB_SECRET_ARN")
ACCESS_DENIED = 1045  # MySQL "Access denied for user"

app = Flask(__name__)
log = logging.getLogger("propertylite")
logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")

_local = threading.local()
# Injected by ECS from Secrets Manager at task start. Never logged.
_password = {"value": os.environ.get("DB_PASSWORD", "")}
_pw_lock = threading.Lock()


class DataUnavailable(Exception):
    """Raised when the database can't be reached; mapped to HTTP 503."""


def _stringify(row):
    # Decimal("2.0") -> "2.0", 450000 -> "450000", NULL -> "" (same as an empty CSV cell)
    return {c: "" if row.get(c) is None else str(row[c]) for c in COLUMNS}


def _connect(password=None):
    import pymysql  # imported lazily so CSV mode needs no DB driver

    ssl = None
    if os.path.exists(DB_SSL_CA):
        ssl = {"ca": DB_SSL_CA}
    return pymysql.connect(
        host=DB_HOST,
        port=DB_PORT,
        user=DB_USER,
        password=_password["value"] if password is None else password,
        database=DB_NAME,
        connect_timeout=3,
        read_timeout=5,
        write_timeout=5,
        charset="utf8mb4",
        cursorclass=pymysql.cursors.DictCursor,
        ssl=ssl,
        autocommit=True,
    )


_sm = {"client": None, "candidates": [], "fetched_at": 0.0}


def _candidate_passwords():
    """Passwords worth trying after an "access denied": AWSCURRENT, then AWSPENDING.

    ECS only injects DB_PASSWORD when a task starts, and RDS rotates its managed
    secret every 7 days. Measured in the rotation drill: RDS changes the DB
    password (and drops open connections) ~9 s BEFORE Secrets Manager moves
    AWSCURRENT to the new version, so for that window the right password is
    only in AWSPENDING. Fetched at most every 2 s per process.
    """
    if not DB_SECRET_ARN:
        return []
    with _pw_lock:
        if time.time() - _sm["fetched_at"] < 2:
            return list(_sm["candidates"])
        try:
            if _sm["client"] is None:
                import boto3  # lazy: CSV mode and tests don't need it

                _sm["client"] = boto3.client("secretsmanager", region_name=DB_SECRET_ARN.split(":")[3])
            out = []
            for stage in ("AWSCURRENT", "AWSPENDING"):
                try:
                    v = _sm["client"].get_secret_value(SecretId=DB_SECRET_ARN, VersionStage=stage)
                    pw = json.loads(v["SecretString"])["password"]
                    if pw not in out:
                        out.append(pw)
                except Exception:  # noqa: BLE001 - there is no AWSPENDING outside a rotation
                    pass
            _sm["candidates"], _sm["fetched_at"] = out, time.time()
            return list(out)
        except Exception as exc:  # noqa: BLE001
            log.error("could not read DB secret: %s", type(exc).__name__)
            return []


def _access_denied(exc):
    return bool(getattr(exc, "args", None)) and exc.args[0] == ACCESS_DENIED


def _conn():
    """One cached connection per worker thread, re-opened if it went stale."""
    conn = getattr(_local, "conn", None)
    try:
        if conn is None:
            conn = _local.conn = _connect()
        else:
            conn.ping(reconnect=True)
        return conn
    except Exception as exc:  # noqa: BLE001 - any driver error means "DB down"
        _local.conn = None
        if _access_denied(exc):
            for pw in _candidate_passwords():
                if pw == _password["value"]:
                    continue
                try:
                    conn = _local.conn = _connect(pw)
                    _password["value"] = pw
                    log.warning("DB password re-read from Secrets Manager after access denied")
                    return conn
                except Exception as exc2:  # noqa: BLE001
                    exc = exc2
        log.error("database connection failed: %s", type(exc).__name__)
        raise DataUnavailable() from exc


def _query(sql, params):
    try:
        with _conn().cursor() as cur:
            cur.execute(sql, params)
            return cur.fetchall()
    except DataUnavailable:
        raise
    except Exception as exc:  # noqa: BLE001
        _local.conn = None
        log.error("query failed: %s", type(exc).__name__)
        raise DataUnavailable() from exc


def load_properties(city=None, listing_id=None, limit=MAX_ROWS):
    """Return up to `limit` listings as dicts of strings.

    DB mode never pulls the whole table: the filter and LIMIT run in MySQL and
    use the L_City index / the L_ListingID unique key.
    """
    if DB_HOST:
        cols = ", ".join(COLUMNS)
        sql = f"SELECT {cols} FROM {DB_TABLE}"
        params = []
        if listing_id is not None:
            sql += " WHERE L_ListingID = %s"
            params.append(listing_id)
        elif city:
            # utf8mb4_0900_ai_ci collation makes this case-insensitive, like the CSV path.
            sql += " WHERE L_City = %s"
            params.append(city)
        sql += " LIMIT %s"
        params.append(int(limit))
        return [_stringify(r) for r in _query(sql, params)]

    with open(DATA_PATH, newline="") as f:
        rows = list(csv.DictReader(f))
    if listing_id is not None:
        rows = [r for r in rows if r.get("L_ListingID") == listing_id]
    elif city:
        rows = [r for r in rows if r.get("L_City", "").lower() == city.lower()]
    return rows[:limit]


@app.errorhandler(DataUnavailable)
def _db_down(_exc):
    return jsonify(error="database unavailable"), 503


@app.route("/health")
def health():
    # Deliberately DB-free: the ALB health check should only say "this process is up".
    return jsonify(status="ok", version=VERSION, commit=COMMIT)


@app.route("/ready")
def ready():
    if not DB_HOST:
        return jsonify(status="ready", source="csv")
    _query("SELECT 1 AS ok", [])
    return jsonify(status="ready", source="mysql")


@app.route("/properties")
def list_properties():
    return jsonify(load_properties(city=request.args.get("city")))


@app.route("/properties/<listing_id>")
def get_property(listing_id):
    rows = load_properties(listing_id=listing_id, limit=1)
    if not rows:
        return jsonify(error="not found"), 404
    return jsonify(rows[0])


if __name__ == "__main__":
    # Local dev only. The container runs gunicorn (see Dockerfile).
    app.run(host="0.0.0.0", port=8080)

"""
Test setup: a throwaway database and tiny fixture files.

The tests NEVER touch the project database. They create their own database
(default despensa_test, dropped and recreated on every run), load the few
rows in tests/fixtures/raw/ and build every layer with the real SQL files.
"""

import os
import sys
from pathlib import Path

import psycopg
import pytest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))

import load_raw  # noqa: E402
from run_pipeline import run_sql_file  # noqa: E402

FIXTURES = ROOT / "tests" / "fixtures" / "raw"
TEST_DB = os.environ.get("POSTGRES_TEST_DB", "despensa_test")


def connect(**overrides):
    conn = psycopg.connect(**{**load_raw.DB_SETTINGS, **overrides}, autocommit=True)
    conn.add_notice_handler(lambda notice: None)
    return conn


@pytest.fixture(scope="session")
def test_db():
    """Create an empty database for the tests and point the loader at it."""
    if not TEST_DB.endswith("_test"):
        raise RuntimeError(f"Refusing to use {TEST_DB!r}: the test database name must end in _test")
    with connect(dbname="postgres") as admin:
        admin.execute(f'DROP DATABASE IF EXISTS "{TEST_DB}" WITH (FORCE)')
        admin.execute(f'CREATE DATABASE "{TEST_DB}"')
    load_raw.DB_SETTINGS["dbname"] = TEST_DB
    yield TEST_DB
    with connect(dbname="postgres") as admin:
        admin.execute(f'DROP DATABASE IF EXISTS "{TEST_DB}" WITH (FORCE)')


@pytest.fixture(scope="session")
def built(test_db):
    """Load the fixtures and build raw, clean, analytics and serving."""
    with connect() as conn:
        run_sql_file(conn, "01_create_raw.sql")
    load_raw.load_all(raw_dir=FIXTURES)
    conn = connect()
    for sql_file in ("02_create_clean.sql", "03_create_analytics.sql", "06_create_serving.sql"):
        run_sql_file(conn, sql_file)
    yield conn
    conn.close()

"""
Grocery price pipeline as an Airflow DAG.

    ingest_inbox -> create_raw_schema -> load_raw -> build_clean -> check_clean
        -> build_analytics -> check_analytics
        -> build_serving -> check_serving -> export_serving

Same steps as scripts/run_pipeline.py, one task each, so a failure shows
exactly which step broke and a rerun can start from that step.

ingest_inbox moves files dropped in data/inbox/ (downloaded by hand: the source
blocks automated clients) into data/raw/ after validating them. load_raw is a short-circuit: if no new or changed file was loaded, the rest is
skipped (nothing to rebuild). Trigger with {"force_rebuild": true} to rebuild
anyway, or {"force_reload": true} to reload every raw file.

The project code is mounted at /opt/airflow/project (see docker-compose.yml).
Heavy imports happen inside the tasks, so parsing this file stays cheap.
"""

import sys
from datetime import timedelta

import pendulum
from airflow.exceptions import AirflowFailException
from airflow.sdk import Param, dag, task

SCRIPTS_DIR = "/opt/airflow/project/scripts"
if SCRIPTS_DIR not in sys.path:
    sys.path.append(SCRIPTS_DIR)


def _connect():
    import psycopg
    from load_raw import DB_SETTINGS

    conn = psycopg.connect(**DB_SETTINGS, autocommit=True)
    conn.add_notice_handler(lambda notice: None)  # "does not exist, skipping" is expected
    return conn


def _run_sql(filename):
    from run_pipeline import run_sql_file

    with _connect() as conn:
        run_sql_file(conn, filename)


def _check(stage):
    from run_pipeline import ANALYTICS_GATES, CLEAN_GATES, SERVING_GATES, run_gates

    gates = {"clean": CLEAN_GATES, "analytics": ANALYTICS_GATES, "serving": SERVING_GATES}[stage]
    with _connect() as conn:
        if not run_gates(conn, stage, gates):
            # Data problems do not fix themselves: fail without retrying.
            raise AirflowFailException(f"A {stage} quality gate failed; see the table above.")


@dag(
    dag_id="despensa_pipeline",
    description="Profeco QQP prices: raw -> clean -> analytics, with quality gates",
    # Profeco publishes irregularly; check every Monday at 07:00 Mexico City time.
    schedule="0 7 * * 1",
    start_date=pendulum.datetime(2026, 12, 1, tz="America/Mexico_City"),
    catchup=False,
    max_active_runs=1,
    default_args={"retries": 1, "retry_delay": timedelta(minutes=2)},
    params={
        "force_reload": Param(False, type="boolean", description="Reload every raw file"),
        "force_rebuild": Param(False, type="boolean", description="Rebuild clean and analytics even if no file changed"),
    },
    tags=["despensa"],
)
def despensa_pipeline():
    @task
    def ingest_inbox():
        from ingest_inbox import ingest_all

        ingested, duplicates, rejected = ingest_all()
        print(f"ingested {ingested}; {duplicates} duplicate(s); {rejected} rejected")
        if rejected:
            # Valid files were still ingested; a rejected one needs a look.
            print("WARNING: some files were rejected, see data/inbox/rejected/")

    @task
    def create_raw_schema():
        _run_sql("01_create_raw.sql")

    @task.short_circuit
    def load_raw(**context):
        from load_raw import load_all

        params = context["params"]
        loaded, skipped, rows = load_all(force=params["force_reload"])
        print(f"loaded {loaded} file(s), {rows:,} rows; skipped {skipped} unchanged")
        if loaded == 0 and not params["force_rebuild"]:
            print("No new data: skipping the rebuild.")
            return False
        return True

    @task(execution_timeout=timedelta(minutes=30))
    def build_clean():
        _run_sql("02_create_clean.sql")

    @task(retries=0)
    def check_clean():
        _check("clean")

    @task(execution_timeout=timedelta(minutes=30))
    def build_analytics():
        _run_sql("03_create_analytics.sql")

    @task(retries=0)
    def check_analytics():
        _check("analytics")

    @task
    def build_serving():
        _run_sql("06_create_serving.sql")

    @task(retries=0)
    def check_serving():
        _check("serving")

    @task
    def export_serving():
        from export_serving import export_all

        with _connect() as conn:
            for name, rows in export_all(conn):
                print(f"{name}: {rows:,} rows")

    (
        ingest_inbox()
        >> create_raw_schema()
        >> load_raw()
        >> build_clean()
        >> check_clean()
        >> build_analytics()
        >> check_analytics()
        >> build_serving()
        >> check_serving()
        >> export_serving()
    )


despensa_pipeline()

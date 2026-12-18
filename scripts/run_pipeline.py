"""
Run the whole pipeline with one command, with quality gates between layers.

    inbox  ->  raw (incremental load)  ->  clean  ->  [clean gates]  ->  analytics  ->  [analytics gates]
        ->  serving  ->  [serving gates]  ->  export serving/*.csv

A quality gate is a check with a PASS/FAIL result. If any gate of a stage
fails, the pipeline stops there and exits with an error, so a bad clean layer
never reaches analytics (the layer that answers and dashboards read).

Usage (from the project root, with the database running):
    python scripts/run_pipeline.py
    python scripts/run_pipeline.py --force     # reload every raw file
"""

import sys
import time
from pathlib import Path

import psycopg

# load_raw.py lives in the same folder: reuse its loader and settings.
from export_serving import export_all
from ingest_inbox import ingest_all
from load_raw import DB_SETTINGS, load_all

PROJECT_ROOT = Path(__file__).resolve().parents[1]
SQL_DIR = PROJECT_ROOT / "sql"

BASKET_ITEMS = 15

# Thresholds, from the values observed in 2026 (see docs/architecture.md).
MAX_CONFLICT_RATE_PCT = 1.0      # observed: 0.13%
MAX_MERGED_PCT_PER_FILE = 3.0    # observed: 1.5% - 2.0%
MAX_UNREPAIRED_PCT = 10.0        # observed: ~5% of damaged values


# --- Quality gates ----------------------------------------------------------
# Each gate: (name, SQL returning one row, function(row) -> True if it passes,
#             what PASS means).

CLEAN_GATES = [
    (
        "Every loaded file reached clean",
        """
        SELECT count(*) FROM raw.load_log AS l
        WHERE NOT EXISTS (SELECT 1 FROM clean.prices AS c WHERE c.source_file = l.source_file)
        """,
        lambda r: r[0] == 0,
        "0 files missing",
    ),
    (
        "No unconvertible prices or dates",
        "SELECT count(*) FROM clean.prices WHERE price IS NULL OR price_date IS NULL",
        lambda r: r[0] == 0,
        "0 rows",
    ),
    (
        "No zero or negative prices",
        "SELECT count(*) FROM clean.prices WHERE price <= 0",
        lambda r: r[0] == 0,
        "0 rows",
    ),
    (
        "Duplicates merged per file within normal range",
        f"""
        SELECT coalesce(max(100.0 * (r.n - c.n) / r.n), 0)
        FROM (SELECT source_file, count(*) AS n FROM raw.prices GROUP BY 1) AS r
        JOIN (SELECT source_file, count(*) AS n FROM clean.prices GROUP BY 1) AS c USING (source_file)
        """,
        lambda r: r[0] <= MAX_MERGED_PCT_PER_FILE,
        f"worst file <= {MAX_MERGED_PCT_PER_FILE}%",
    ),
    (
        "Price conflict rate within normal range",
        """
        SELECT 100.0 * count(*) / (SELECT count(*) FROM clean.prices)
        FROM (
            SELECT 1 FROM clean.prices
            GROUP BY store_id, product_name, presentation, brand, category, price_date
            HAVING count(DISTINCT price) > 1
        ) AS c
        """,
        lambda r: r[0] <= MAX_CONFLICT_RATE_PCT,
        f"<= {MAX_CONFLICT_RATE_PCT}%",
    ),
    (
        "Damaged text mostly repaired",
        """
        SELECT coalesce(100.0 * count(*) FILTER (WHERE status <> 'repaired')
                        / nullif(count(*), 0), 0)
        FROM clean.text_repairs
        """,
        lambda r: r[0] <= MAX_UNREPAIRED_PCT,
        f"unrepaired <= {MAX_UNREPAIRED_PCT}% of damaged values",
    ),
]

ANALYTICS_GATES = [
    (
        "Reconciliation: observations = clean rows",
        """
        SELECT (SELECT sum(observations) FROM analytics.fact_price)
             - (SELECT count(*) FROM clean.prices)
        """,
        lambda r: r[0] == 0,
        "difference = 0",
    ),
    (
        f"Basket has {BASKET_ITEMS} items",
        "SELECT count(DISTINCT basket_item) FROM analytics.basket_v1",
        lambda r: r[0] == BASKET_ITEMS,
        f"= {BASKET_ITEMS}",
    ),
    (
        "Full basket in Mexico City in every fortnight",
        """
        SELECT count(*) FROM (
            SELECT dd.fortnight
            FROM analytics.fact_price  AS f
            JOIN analytics.dim_date    AS dd USING (price_date)
            JOIN analytics.dim_product AS d  USING (product_id)
            JOIN analytics.dim_store   AS s  USING (store_id)
            JOIN analytics.basket_v1   AS b  ON b.product_name = d.product_name
                                            AND b.presentation = d.presentation
            WHERE f.is_grocery AND unaccent(s.state) = 'Ciudad de Mexico'
            GROUP BY dd.fortnight
            HAVING count(DISTINCT b.basket_item) < 15
        ) AS incomplete
        """,
        lambda r: r[0] == 0,
        "0 incomplete fortnights",
    ),
]


SERVING_GATES = [
    (
        f"Every published fortnight has all {BASKET_ITEMS} items",
        f"SELECT count(*) FROM serving.basket_total WHERE items <> {BASKET_ITEMS}",
        lambda r: r[0] == 0,
        "0 incomplete fortnights",
    ),
    (
        "Serving basket matches analytics (fortnights with data)",
        """
        SELECT (SELECT count(*) FROM serving.basket_total)
             - (SELECT count(*) FROM serving.fortnights WHERE has_data = 1)
        """,
        lambda r: r[0] == 0,
        "difference = 0",
    ),
    (
        "At least one chain ranked in every published fortnight",
        """
        SELECT count(*) FROM serving.basket_total AS t
        WHERE NOT EXISTS (SELECT 1 FROM serving.chain_basket AS c WHERE c.fortnight = t.fortnight)
        """,
        lambda r: r[0] == 0,
        "0 fortnights without a ranking",
    ),
]


# --- Steps ------------------------------------------------------------------

def run_sql_file(conn, filename):
    """Run a SQL file (several statements, no parameters) as one script."""
    sql = (SQL_DIR / filename).read_text(encoding="utf-8")
    conn.execute(sql)


def run_gates(conn, stage, gates):
    """Run every gate of a stage, print a PASS/FAIL table, return True if all pass."""
    print(f"\n  Quality gates: {stage}")
    all_passed = True
    for name, sql, check, expected in gates:
        row = conn.execute(sql).fetchone()
        passed = check(row)
        all_passed = all_passed and passed
        value = row[0]
        if value is None:
            shown = "NULL"
        elif isinstance(value, int):
            shown = f"{value:,}"
        else:
            shown = f"{value:,.2f}"
        status = "PASS" if passed else "FAIL"
        print(f"    [{status}] {name}: {shown}  (expected {expected})")
    return all_passed


def step(title):
    print(f"\n== {title} " + "=" * max(0, 60 - len(title)))
    return time.perf_counter()


def done(start):
    print(f"  done in {time.perf_counter() - start:.1f} s")


def main():
    force = "--force" in sys.argv
    pipeline_start = time.perf_counter()

    t = step("0. Raw: ingest files dropped in data/inbox/")
    ingested, duplicates, rejected = ingest_all()
    print(f"  ingested {len(ingested)} file(s), {duplicates} duplicate(s), {rejected} rejected")
    done(t)

    with psycopg.connect(**DB_SETTINGS, autocommit=True) as conn:
        # Notices such as "table does not exist, skipping" are expected noise.
        conn.add_notice_handler(lambda notice: None)

        t = step("1. Raw: schema")
        run_sql_file(conn, "01_create_raw.sql")
        done(t)

    t = step("2. Raw: incremental load")
    loaded, skipped, rows = load_all(force=force)
    print(f"  loaded {loaded} file(s), {rows:,} rows; skipped {skipped} unchanged")
    done(t)

    with psycopg.connect(**DB_SETTINGS, autocommit=True) as conn:
        conn.add_notice_handler(lambda notice: None)

        t = step("3. Clean: decode, repair, type, deduplicate")
        run_sql_file(conn, "02_create_clean.sql")
        done(t)

        if not run_gates(conn, "clean", CLEAN_GATES):
            print("\nPIPELINE STOPPED: a clean gate failed. Analytics was NOT rebuilt;")
            print("it still holds the last version that passed every gate.")
            sys.exit(1)

        t = step("4. Analytics: star schema")
        run_sql_file(conn, "03_create_analytics.sql")
        done(t)

        if not run_gates(conn, "analytics", ANALYTICS_GATES):
            print("\nPIPELINE FAILED: an analytics gate failed. Review before using the results.")
            sys.exit(1)

        t = step("5. Serving: tables for dashboards")
        run_sql_file(conn, "06_create_serving.sql")
        done(t)

        if not run_gates(conn, "serving", SERVING_GATES):
            print("\nPIPELINE FAILED: a serving gate failed. Files in serving/ were NOT updated.")
            sys.exit(1)

        t = step("6. Serving: export CSV files to serving/")
        for name, rows in export_all(conn):
            print(f"  {name}: {rows:,} rows")
        done(t)

    minutes = (time.perf_counter() - pipeline_start) / 60
    print(f"\nPIPELINE OK in {minutes:.1f} min. Every gate passed.")


if __name__ == "__main__":
    main()

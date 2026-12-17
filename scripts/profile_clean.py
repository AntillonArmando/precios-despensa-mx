"""
Profile the clean build: time every statement of sql/02_create_clean.sql.

The two heavy CREATE TABLE ... AS statements run under
EXPLAIN (ANALYZE, BUFFERS), so PostgreSQL reports the time of every node in
the plan (joins, sorts, aggregates) and how much it spilled to disk.
Plans are saved to data/profile/ (gitignored).

Everything runs inside one transaction that is ROLLED BACK at the end,
so the clean layer is left exactly as it was.

Usage (from the project root, with the database running):
    python -u scripts/profile_clean.py
"""

import re
import time
from pathlib import Path

import psycopg

from load_raw import DB_SETTINGS

PROJECT_ROOT = Path(__file__).resolve().parents[1]
SQL_FILE = PROJECT_ROOT / "sql" / "02_create_clean.sql"
OUT_DIR = PROJECT_ROOT / "data" / "profile"

# Statements to run under EXPLAIN ANALYZE (matched on their first line).
EXPLAIN_TARGETS = ("CREATE TABLE clean.text_repairs", "CREATE TABLE clean.prices")

SETTINGS = ("work_mem", "maintenance_work_mem", "shared_buffers", "temp_buffers",
            "max_parallel_workers_per_gather")


def split_statements(sql: str) -> list[str]:
    """Split the file on ';' at the end of a line. Comment-only chunks are dropped."""
    chunks = re.split(r";[ \t]*\r?\n", sql)
    statements = []
    for chunk in chunks:
        code = "\n".join(l for l in chunk.splitlines() if not l.strip().startswith("--")).strip()
        if code:
            statements.append(code.rstrip(";"))
    return statements


def label(stmt: str) -> str:
    first = " ".join(stmt.split())
    return first[:70]


def main() -> None:
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    statements = split_statements(SQL_FILE.read_text(encoding="utf-8"))

    results = []  # (label, seconds)
    with psycopg.connect(**DB_SETTINGS, autocommit=True) as conn:
        print("PostgreSQL settings:")
        for name in SETTINGS:
            value = conn.execute(f"SHOW {name}").fetchone()[0]
            print(f"  {name:32} {value}")
        print()

        total_start = time.perf_counter()
        for stmt in statements:
            upper = stmt.upper()
            if upper == "COMMIT":
                stmt = "ROLLBACK"  # leave the clean layer untouched
            name = label(stmt)
            explain = name.startswith(EXPLAIN_TARGETS)
            sql = f"EXPLAIN (ANALYZE, BUFFERS) {stmt}" if explain else stmt

            print(f"> {name}", flush=True)
            start = time.perf_counter()
            cur = conn.execute(sql)
            seconds = time.perf_counter() - start
            results.append((name, seconds))
            print(f"  {seconds:8.1f} s", flush=True)

            if explain:
                plan = "\n".join(row[0] for row in cur.fetchall())
                target = "text_repairs" if "text_repairs" in name else "prices"
                path = OUT_DIR / f"plan_{target}.txt"
                path.write_text(plan, encoding="utf-8")
                print(f"  plan saved to {path.relative_to(PROJECT_ROOT)}")

        total = time.perf_counter() - total_start

    print("\n== Slowest statements " + "=" * 50)
    for name, seconds in sorted(results, key=lambda r: r[1], reverse=True)[:8]:
        print(f"  {seconds:8.1f} s  {100 * seconds / total:5.1f}%  {name}")
    print(f"\n  total {total:.1f} s (rolled back, nothing changed)")


if __name__ == "__main__":
    main()

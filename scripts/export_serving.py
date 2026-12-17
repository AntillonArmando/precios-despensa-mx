"""
Export every table of the serving schema to serving/<table>.csv.

These small files are what dashboards read (Power BI, Streamlit), so the
dashboards never need access to the database.

Rows are sorted by every column, so the same data always produces the same
bytes: rebuilding without new data leaves git with nothing to commit.

Usage (from the project root, with the database running):
    python scripts/export_serving.py
"""

from pathlib import Path

import psycopg

from load_raw import DB_SETTINGS

PROJECT_ROOT = Path(__file__).resolve().parents[1]
SERVING_DIR = PROJECT_ROOT / "serving"


def export_all(conn) -> list[tuple[str, int]]:
    SERVING_DIR.mkdir(exist_ok=True)
    tables = [
        row[0]
        for row in conn.execute(
            "SELECT table_name FROM information_schema.tables "
            "WHERE table_schema = 'serving' ORDER BY table_name"
        )
    ]
    if not tables:
        raise RuntimeError("Schema serving has no tables: run sql/06_create_serving.sql first.")

    written = []
    for table in tables:
        n_cols = conn.execute(
            "SELECT count(*) FROM information_schema.columns "
            "WHERE table_schema = 'serving' AND table_name = %s",
            (table,),
        ).fetchone()[0]
        order_by = ", ".join(str(i) for i in range(1, n_cols + 1))
        path = SERVING_DIR / f"{table}.csv"
        with path.open("wb") as f, conn.cursor().copy(
            f"COPY (SELECT * FROM serving.{table} ORDER BY {order_by}) "
            "TO STDOUT WITH (FORMAT csv, HEADER, ENCODING 'UTF8')"
        ) as copy:
            for chunk in copy:
                f.write(chunk)
        rows = conn.execute(f"SELECT count(*) FROM serving.{table}").fetchone()[0]
        written.append((path.name, rows))
    return written


def main():
    with psycopg.connect(**DB_SETTINGS) as conn:
        for name, rows in export_all(conn):
            print(f"  {name}: {rows:,} rows")


if __name__ == "__main__":
    main()

"""
Load source CSV files into the raw layer (raw.prices).

For each CSV file in data/raw/:
  1. Check its header: the 15 required columns in order, then only
     known optional columns (added by Profeco in some files).
  2. In ONE transaction:
       - delete any rows previously loaded from this file,
       - insert every row of the file,
       - record the load in raw.load_log.
  3. Check that the rows in the database match the rows read from the file.
     If they don't, the whole transaction is rolled back.

Loading the same file twice leaves the same result as loading it once.

Incremental: each file's SHA-256 fingerprint is stored in raw.load_log.
A file already loaded with the same fingerprint is skipped. A new or
changed file is (re)loaded. Use --force to reload everything.

Usage (from the project root, with the database running):
    python scripts/load_raw.py
    python scripts/load_raw.py --force
"""

import csv
import hashlib
import os
import sys
import time
from pathlib import Path

import psycopg
from dotenv import load_dotenv

# --- Configuration ----------------------------------------------------------

PROJECT_ROOT = Path(__file__).resolve().parents[1]
RAW_DATA_DIR = PROJECT_ROOT / "data" / "raw"

# Columns every file must have, in this order.
REQUIRED_COLUMNS = [
    "producto", "presentacion", "marca", "categoria", "catalogo", "precio",
    "fecha_registro", "cadena_comercial", "giro", "nombre_comercial",
    "direccion", "estado", "municipio", "latitud", "longitud",
]

# Columns Profeco added in some files only (June 2026). Accepted after the
# required ones and stored in raw; NULL for files that do not have them.
OPTIONAL_COLUMNS = ["folio", "cv_producto", "cv_marca"]

# Credentials come from .env (never written in the code).
load_dotenv(PROJECT_ROOT / ".env")

DB_SETTINGS = {
    # localhost from your machine; "postgres" (the service name) inside Docker.
    "host": os.environ.get("POSTGRES_HOST", "localhost"),
    "port": int(os.environ.get("POSTGRES_PORT", "5432")),
    "dbname": os.environ["POSTGRES_DB"],
    "user": os.environ["POSTGRES_USER"],
    "password": os.environ["POSTGRES_PASSWORD"],
}

LOG_SQL = """
    INSERT INTO raw.load_log (source_file, row_count, file_sha256)
    VALUES (%s, %s, %s)
    ON CONFLICT (source_file)
    DO UPDATE SET row_count = EXCLUDED.row_count,
                  file_sha256 = EXCLUDED.file_sha256,
                  loaded_at = now()
"""


def file_sha256(path):
    """Fingerprint of a file: changes if even one byte of the file changes."""
    digest = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def already_loaded(conn, source_file, sha256):
    """True if this exact file (same name, same fingerprint) is already in raw."""
    row = conn.execute(
        "SELECT file_sha256 FROM raw.load_log WHERE source_file = %s", (source_file,)
    ).fetchone()
    return row is not None and row[0] == sha256


def load_file(conn, csv_path, sha256):
    """Load one CSV into raw.prices. Returns the number of rows loaded."""
    source_file = csv_path.name

    # utf-8-sig removes the BOM found during exploration.
    with open(csv_path, encoding="utf-8-sig", newline="") as f:
        reader = csv.reader(f)
        header = next(reader)

        # 1. Schema check: the 15 required columns first, then only known extras.
        #    Fail fast if Profeco changes the format in an unknown way.
        extras = header[len(REQUIRED_COLUMNS):]
        if header[:len(REQUIRED_COLUMNS)] != REQUIRED_COLUMNS or any(
            column not in OPTIONAL_COLUMNS for column in extras
        ):
            raise ValueError(
                f"{source_file}: unexpected columns.\n"
                f"  Required: {REQUIRED_COLUMNS}\n"
                f"  Optional: {OPTIONAL_COLUMNS}\n"
                f"  Found:    {header}"
            )
        if extras:
            print(f"    {source_file}: extra columns {extras}")

        # COPY the columns this file actually has, plus the source file name.
        copy_sql = f"COPY raw.prices ({', '.join(header)}, source_file) FROM STDIN"

        # 2. Everything below runs in a single transaction.
        with conn.transaction():
            with conn.cursor() as cur:
                cur.execute("DELETE FROM raw.prices WHERE source_file = %s", (source_file,))

                rows_read = 0
                with cur.copy(copy_sql) as copy:
                    # Line 1 is the header, so data starts on line 2.
                    for line_number, row in enumerate(reader, start=2):
                        if len(row) != len(header):
                            raise ValueError(
                                f"{source_file}, line {line_number}: "
                                f"expected {len(header)} values, found {len(row)}"
                            )
                        # Empty strings are stored as NULL (missing value).
                        values = [value if value != "" else None for value in row]
                        copy.write_row(values + [source_file])
                        rows_read += 1

                # 3. Reconciliation: what is in the database must match the file.
                cur.execute("SELECT count(*) FROM raw.prices WHERE source_file = %s", (source_file,))
                rows_in_db = cur.fetchone()[0]
                if rows_in_db != rows_read:
                    raise ValueError(
                        f"{source_file}: read {rows_read:,} rows but found {rows_in_db:,} in the database"
                    )

                cur.execute(LOG_SQL, (source_file, rows_read, sha256))

    return rows_read


def load_all(force=False, raw_dir=RAW_DATA_DIR):
    """
    Load every CSV in raw_dir (default data/raw/) that is new or changed.
    Returns (files_loaded, files_skipped, rows_loaded).
    """
    csv_files = sorted(Path(raw_dir).glob("*.csv"))
    if not csv_files:
        raise FileNotFoundError(f"No CSV files found in {raw_dir}")

    loaded, skipped, total_rows = 0, 0, 0
    # autocommit=True: nothing is committed implicitly; each conn.transaction()
    # block in load_file is its own explicit transaction (all or nothing per file).
    with psycopg.connect(**DB_SETTINGS, autocommit=True) as conn:
        for csv_path in csv_files:
            sha256 = file_sha256(csv_path)
            if not force and already_loaded(conn, csv_path.name, sha256):
                print(f"  {csv_path.name}: unchanged, skipped")
                skipped += 1
                continue
            start = time.perf_counter()
            rows = load_file(conn, csv_path, sha256)
            seconds = time.perf_counter() - start
            print(f"  {csv_path.name}: {rows:,} rows in {seconds:.1f} s")
            loaded += 1
            total_rows += rows
    return loaded, skipped, total_rows


def main():
    force = "--force" in sys.argv
    loaded, skipped, rows = load_all(force=force)
    print(f"Done. Loaded {loaded} file(s) ({rows:,} rows), skipped {skipped} unchanged.")


if __name__ == "__main__":
    main()

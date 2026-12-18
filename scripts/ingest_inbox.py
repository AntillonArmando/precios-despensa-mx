"""
Ingest new Profeco files from the landing zone (data/inbox/) into data/raw/.

datos.gob.mx sits behind a bot protection service that rejects automated
clients, and this project does not try to get around it. So the one manual
step is downloading a file in a browser and dropping it, unrenamed, into
data/inbox/. Everything after that is automatic:

  1. Name:   Profeco's b<MM>_<YYYY>_q<1|2>.csv becomes qqp_<YYYY>_<MM>_q<1|2>.csv
             (a browser suffix such as " (1)" is ignored).
  2. Header: the required columns must be there, or the file is rejected.
  3. MD5:    a file identical to the one already in data/raw/ is a duplicate.
  4. Move:   os.replace, atomic: data/raw/ holds the old file or the new one,
             never half of one.

Rejected files go to data/inbox/rejected/ and are reported; they never reach
data/raw/, so a bad download cannot break the pipeline.

Usage (from the project root):
    python scripts/ingest_inbox.py
"""

import hashlib
import os
import re
from pathlib import Path

from load_raw import PROJECT_ROOT, RAW_DATA_DIR, REQUIRED_COLUMNS

INBOX_DIR = Path(os.environ.get("QQP_INBOX", PROJECT_ROOT / "data" / "inbox"))

PROFECO_NAME = re.compile(r"^b(\d{2})_(\d{4})_q([12])(?: \(\d+\))?\.csv$", re.IGNORECASE)
PROJECT_NAME = re.compile(r"^qqp_(\d{4})_(\d{2})_q([12])(?: \(\d+\))?\.csv$", re.IGNORECASE)


def target_name(filename):
    """Project file name for a dropped file, or None if it is not a fortnight CSV."""
    match = PROFECO_NAME.match(filename)
    if match:
        month, year, half = match.groups()
    else:
        match = PROJECT_NAME.match(filename)
        if not match:
            return None
        year, month, half = match.groups()
    if not 1 <= int(month) <= 12:
        return None
    return f"qqp_{year}_{month}_q{half}.csv"


def file_md5(path):
    digest = hashlib.md5()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def header_ok(path):
    with open(path, encoding="utf-8-sig", newline="") as f:
        header = f.readline().strip().split(",")
    return header[:len(REQUIRED_COLUMNS)] == REQUIRED_COLUMNS


def reject(path, inbox, reason):
    rejected_dir = inbox / "rejected"
    rejected_dir.mkdir(exist_ok=True)
    os.replace(path, rejected_dir / path.name)
    print(f"  REJECTED {path.name}: {reason} (moved to {rejected_dir})")


def ingest_all(inbox=INBOX_DIR, raw_dir=RAW_DATA_DIR):
    """Move every valid file from the inbox to raw. Returns (ingested, duplicates, rejected)."""
    inbox, raw_dir = Path(inbox), Path(raw_dir)
    inbox.mkdir(parents=True, exist_ok=True)
    raw_dir.mkdir(parents=True, exist_ok=True)

    ingested, duplicates, rejected = [], 0, 0
    for path in sorted(p for p in inbox.iterdir() if p.is_file()):
        if path.name.startswith("."):
            continue  # .gitkeep and the like
        name = target_name(path.name)
        if name is None:
            reject(path, inbox, "not a Profeco fortnight file name (expected b<MM>_<YYYY>_q<1|2>.csv)")
            rejected += 1
            continue
        if not header_ok(path):
            reject(path, inbox, "unexpected header")
            rejected += 1
            continue
        dest = raw_dir / name
        if dest.exists() and file_md5(dest) == file_md5(path):
            path.unlink()
            print(f"  {path.name}: identical to {name}, removed from the inbox")
            duplicates += 1
            continue
        action = "replaced" if dest.exists() else "added"
        os.replace(path, dest)
        print(f"  {path.name} -> {name} ({action})")
        ingested.append(name)
    return ingested, duplicates, rejected


def main():
    ingested, duplicates, rejected = ingest_all()
    print(f"Done. Ingested {len(ingested)} file(s), {duplicates} duplicate(s), {rejected} rejected.")


if __name__ == "__main__":
    main()

"""Raw layer: the loader is idempotent, incremental and strict about the format."""

import shutil

import pytest

import load_raw
from conftest import FIXTURES, connect


def test_every_row_is_loaded(built):
    rows = dict(built.execute("SELECT source_file, count(*) FROM raw.prices GROUP BY 1").fetchall())
    assert rows == {"qqp_2026_01_q1.csv": 2, "qqp_2026_06_q2.csv": 1, "qqp_2026_07_q1.csv": 5}


def test_extra_june_columns_are_kept(built):
    folio = built.execute(
        "SELECT folio FROM raw.prices WHERE source_file = 'qqp_2026_06_q2.csv'"
    ).fetchone()[0]
    assert folio == "1"


def test_unchanged_files_are_skipped(built):
    loaded, skipped, rows = load_raw.load_all(raw_dir=FIXTURES)
    assert (loaded, skipped, rows) == (0, 3, 0)


def test_forced_reload_does_not_duplicate(built):
    before = built.execute("SELECT count(*) FROM raw.prices").fetchone()[0]
    loaded, _, rows = load_raw.load_all(force=True, raw_dir=FIXTURES)
    after = built.execute("SELECT count(*) FROM raw.prices").fetchone()[0]
    assert (loaded, rows) == (3, 8)
    assert after == before == 8


def test_unknown_column_is_rejected(built, tmp_path):
    bad = tmp_path / "qqp_2099_01_q1.csv"
    original = (FIXTURES / "qqp_2026_07_q1.csv").read_text(encoding="utf-8")
    bad.write_text(original.replace("longitud", "longitude", 1), encoding="utf-8")
    with connect() as conn, pytest.raises(ValueError, match="unexpected columns"):
        load_raw.load_file(conn, bad, load_raw.file_sha256(bad))


def test_fingerprint_changes_with_one_byte(tmp_path):
    a = tmp_path / "a.csv"
    shutil.copy(FIXTURES / "qqp_2026_07_q1.csv", a)
    before = load_raw.file_sha256(a)
    a.write_bytes(a.read_bytes() + b" ")
    assert load_raw.file_sha256(a) != before

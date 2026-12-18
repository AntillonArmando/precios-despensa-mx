"""Landing zone: names mapped, bad files rejected, duplicates dropped, moves atomic."""

import shutil

from conftest import FIXTURES

import ingest_inbox

GOOD = FIXTURES / "qqp_2026_07_q1.csv"


def test_profeco_names_are_mapped():
    assert ingest_inbox.target_name("b07_2026_q1.csv") == "qqp_2026_07_q1.csv"
    assert ingest_inbox.target_name("b07_2026_q2 (1).csv") == "qqp_2026_07_q2.csv"
    assert ingest_inbox.target_name("qqp_2026_08_q1.csv") == "qqp_2026_08_q1.csv"
    assert ingest_inbox.target_name("b13_2026_q1.csv") is None
    assert ingest_inbox.target_name("diccionario.csv") is None


def test_new_file_is_moved_to_raw(tmp_path):
    inbox, raw = tmp_path / "inbox", tmp_path / "raw"
    inbox.mkdir()
    shutil.copy(GOOD, inbox / "b07_2026_q1.csv")
    assert ingest_inbox.ingest_all(inbox, raw) == (["qqp_2026_07_q1.csv"], 0, 0)
    assert (raw / "qqp_2026_07_q1.csv").read_bytes() == GOOD.read_bytes()
    assert not (inbox / "b07_2026_q1.csv").exists()


def test_identical_file_is_a_duplicate(tmp_path):
    inbox, raw = tmp_path / "inbox", tmp_path / "raw"
    inbox.mkdir()
    raw.mkdir()
    shutil.copy(GOOD, raw / "qqp_2026_07_q1.csv")
    shutil.copy(GOOD, inbox / "b07_2026_q1.csv")
    assert ingest_inbox.ingest_all(inbox, raw) == ([], 1, 0)
    assert not (inbox / "b07_2026_q1.csv").exists()


def test_bad_header_never_reaches_raw(tmp_path):
    inbox, raw = tmp_path / "inbox", tmp_path / "raw"
    inbox.mkdir()
    (inbox / "b08_2026_q1.csv").write_text("not,a,profeco,file\n1,2,3,4\n", encoding="utf-8")
    assert ingest_inbox.ingest_all(inbox, raw) == ([], 0, 1)
    assert not (raw / "qqp_2026_08_q1.csv").exists()
    assert (inbox / "rejected" / "b08_2026_q1.csv").exists()


def test_unknown_name_is_rejected(tmp_path):
    inbox, raw = tmp_path / "inbox", tmp_path / "raw"
    inbox.mkdir()
    shutil.copy(GOOD, inbox / "precios_julio.csv")
    assert ingest_inbox.ingest_all(inbox, raw) == ([], 0, 1)
    assert (inbox / "rejected" / "precios_julio.csv").exists()

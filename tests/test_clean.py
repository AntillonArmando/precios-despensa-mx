"""Clean layer: text damage is fixed, duplicates merged, conflicts kept."""

from conftest import connect
from run_pipeline import run_sql_file


def one(conn, sql, *params):
    # Pass params only when there are some: with params (even empty), psycopg
    # treats every % as a placeholder, and LIKE 'Az%' breaks.
    return conn.execute(sql, params or None).fetchone()


def test_row_count(built):
    # 8 raw rows; the July cross-catalog pair becomes one row.
    assert one(built, "SELECT count(*) FROM clean.prices")[0] == 7


def test_cp850_file_is_decoded(built):
    name, municipality, state, fixed = one(
        built,
        "SELECT product_name, municipality, state, encoding_fixed FROM clean.prices "
        "WHERE source_file = 'qqp_2026_01_q1.csv' AND product_name LIKE 'Az%'",
    )
    assert (name, municipality, state, fixed) == ("Az\u00facar", "Benito Ju\u00e1rez", "Ciudad de M\u00e9xico", True)


def test_clean_file_is_not_touched(built):
    # A genuine e-acute in a clean file must stay an e-acute.
    name, brand, fixed = one(
        built, "SELECT product_name, brand, encoding_fixed FROM clean.prices WHERE product_name LIKE 'Caf%'"
    )
    assert (name, brand, fixed) == ("Caf\u00e9 Soluble", "Nescaf\u00e9", False)


def test_question_marks_are_repaired(built):
    store, municipality, repaired = one(
        built, "SELECT store_name, municipality, text_repaired FROM clean.prices WHERE source_file = 'qqp_2026_06_q2.csv'"
    )
    assert (store, municipality, repaired) == ("Chedraui Coyoac\u00e1n", "Coyoac\u00e1n", True)


def test_store_key_survives_damaged_text(built):
    # Same store, three spellings (CP850, '?', correct): one store_id per store.
    stores = built.execute(
        "SELECT store_name, count(DISTINCT store_id) FROM clean.prices GROUP BY 1 ORDER BY 1"
    ).fetchall()
    assert stores == [("Chedraui Coyoac\u00e1n", 1), ("Soriana Centro", 1)]


def test_cross_catalog_duplicate_is_merged(built):
    catalogs, is_pacic = one(
        built,
        "SELECT catalogs, is_pacic FROM clean.prices "
        "WHERE source_file = 'qqp_2026_07_q1.csv' AND product_name LIKE 'Az%'",
    )
    assert (catalogs, is_pacic) == (["basicos", "pacic"], True)


def test_no_brand_becomes_null(built):
    assert one(built, "SELECT count(*) FROM clean.prices WHERE brand = 'S/M'")[0] == 0


def test_price_conflict_is_kept_in_clean(built):
    prices = built.execute(
        "SELECT price FROM clean.prices WHERE store_name LIKE 'Chedraui%' "
        "AND price_date = '2026-07-03' ORDER BY price"
    ).fetchall()
    assert [float(p[0]) for p in prices] == [20.0, 22.0]


def test_clean_build_is_idempotent(built):
    snapshot = "CREATE TEMP TABLE before_rebuild AS SELECT * FROM clean.prices"
    diff = (
        "SELECT (SELECT count(*) FROM (SELECT * FROM clean.prices EXCEPT ALL SELECT * FROM before_rebuild) a)"
        " + (SELECT count(*) FROM (SELECT * FROM before_rebuild EXCEPT ALL SELECT * FROM clean.prices) b)"
    )
    with connect() as conn:
        conn.execute(snapshot)
        run_sql_file(conn, "02_create_clean.sql")
        assert conn.execute(diff).fetchone()[0] == 0

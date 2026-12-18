"""Analytics and serving: conflicts resolved by the median, exports are deterministic."""

import export_serving


def test_conflict_resolved_by_median(built):
    price, observations, conflict = built.execute(
        "SELECT f.price_mxn, f.observations, f.has_conflict "
        "FROM analytics.fact_price AS f JOIN analytics.dim_store AS s USING (store_id) "
        "WHERE s.store_name LIKE 'Chedraui%' AND f.price_date = '2026-07-03'"
    ).fetchone()
    assert (float(price), observations, conflict) == (21.0, 2, True)


def test_reconciliation(built):
    diff = built.execute(
        "SELECT (SELECT sum(observations) FROM analytics.fact_price) - (SELECT count(*) FROM clean.prices)"
    ).fetchone()[0]
    assert diff == 0


def test_serving_export_is_byte_identical(built, tmp_path, monkeypatch):
    first, second = tmp_path / "first", tmp_path / "second"
    monkeypatch.setattr(export_serving, "SERVING_DIR", first)
    export_serving.export_all(built)
    monkeypatch.setattr(export_serving, "SERVING_DIR", second)
    export_serving.export_all(built)
    files = sorted(p.name for p in first.glob("*.csv"))
    assert files, "nothing was exported"
    for name in files:
        assert (first / name).read_bytes() == (second / name).read_bytes(), name

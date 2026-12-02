-- Data quality checks for the clean layer.
-- Expected values come from the exploration of the first file (prueba01.csv).

\echo '1. Rows: raw vs clean (expected 665,909 -> 656,063)'
SELECT
    (SELECT count(*) FROM raw.prices)   AS raw_rows,
    (SELECT count(*) FROM clean.prices) AS clean_rows,
    (SELECT count(*) FROM raw.prices) - (SELECT count(*) FROM clean.prices) AS merged_duplicates;

\echo '2. Distinct stores (expected 1,779, same as validate_store_key.py)'
SELECT count(DISTINCT store_id) AS stores FROM clean.prices;

\echo '3. Values that could not be converted (expected 0 except 2 stores without coordinates)'
SELECT
    count(*) FILTER (WHERE price IS NULL)      AS bad_prices,
    count(*) FILTER (WHERE price_date IS NULL) AS bad_dates,
    count(*) FILTER (WHERE latitude IS NULL)   AS rows_without_coordinates,
    count(DISTINCT store_id) FILTER (WHERE latitude IS NULL) AS stores_without_coordinates
FROM clean.prices;

\echo '4. Catalogs (expected: rows in 2 catalogs = merged duplicates = 9,846)'
SELECT
    count(*) FILTER (WHERE cardinality(catalogs) > 1)  AS rows_in_several_catalogs,
    count(*) FILTER (WHERE is_pacic)                   AS pacic_rows,
    count(*) FILTER (WHERE catalogs = ARRAY['PACIC'])  AS pacic_only
FROM clean.prices;

\echo '5. Conflicts: same product, store and date with more than one price'
SELECT
    count(*)                                                        AS conflicts,
    round(100.0 * count(*) / (SELECT count(*) FROM clean.prices), 2) AS conflict_rate_pct
FROM (
    SELECT 1
    FROM clean.prices
    GROUP BY store_id, product_name, presentation, brand, category, price_date
    HAVING count(DISTINCT price) > 1
) AS c;

\echo '6. Non-positive prices (expected 0)'
SELECT count(*) AS non_positive_prices FROM clean.prices WHERE price <= 0;

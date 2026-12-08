-- Data quality checks for the clean layer.
-- Expected values for the first file (qqp_2026_07_q1.csv) come from the exploration.

\echo '1. Rows per file: raw vs clean (merged = duplicates across catalogs)'
SELECT
    r.source_file,
    r.raw_rows,
    c.clean_rows,
    r.raw_rows - c.clean_rows AS merged_duplicates
FROM (SELECT source_file, count(*) AS raw_rows FROM raw.prices GROUP BY source_file) AS r
JOIN (SELECT source_file, count(*) AS clean_rows FROM clean.prices GROUP BY source_file) AS c
  USING (source_file)
ORDER BY r.source_file;

\echo '2. Distinct stores across all files (first file alone: 1,779)'
SELECT count(DISTINCT store_id) AS stores FROM clean.prices;

\echo '3. Values that could not be converted (expected 0 except 2 stores without coordinates)'
SELECT
    count(*) FILTER (WHERE price IS NULL)      AS bad_prices,
    count(*) FILTER (WHERE price_date IS NULL) AS bad_dates,
    count(*) FILTER (WHERE latitude IS NULL)   AS rows_without_coordinates,
    count(DISTINCT store_id) FILTER (WHERE latitude IS NULL) AS stores_without_coordinates
FROM clean.prices;

\echo '4. Catalogs (rows in several catalogs + exact duplicates = merged duplicates)'
SELECT
    count(*) FILTER (WHERE cardinality(catalogs) > 1)  AS rows_in_several_catalogs,
    count(*) FILTER (WHERE is_pacic)                   AS pacic_rows,
    count(*) FILTER (WHERE catalogs = ARRAY['pacic'])  AS pacic_only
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

\echo '7. Text repairs: damaged values (with ?) found in raw, by result'
SELECT column_name, status, count(*) AS distinct_values
FROM clean.text_repairs
GROUP BY column_name, status
ORDER BY column_name, status;

\echo '8. Rows touched by a fix, per file (encoding = whole file decoded; repaired = ? fixed)'
SELECT source_file,
       bool_or(encoding_fixed)               AS encoding_fixed,
       count(*) FILTER (WHERE text_repaired) AS repaired_rows,
       count(*)                              AS rows
FROM clean.prices
GROUP BY source_file
ORDER BY source_file;

\echo '9. Catalog names after normalization (one spelling each)'
SELECT c AS catalog, count(*) AS rows
FROM clean.prices, unnest(catalogs) AS c
GROUP BY c
ORDER BY rows DESC;

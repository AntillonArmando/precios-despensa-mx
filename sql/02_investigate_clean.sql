-- Investigation of two findings from 02_check_clean.sql (first file, July 2026):
--   A) Merged duplicates that do not involve PACIC (208).
--   B) Conflicts: same product, store and date with more than one price (896).
-- Results and decisions are documented in docs/architecture.md.

\echo 'A. Catalog combinations among merged duplicates'
SELECT array_to_string(catalogs, ' + ') AS catalogs, count(*) AS merged_rows
FROM clean.prices
WHERE cardinality(catalogs) > 1
GROUP BY catalogs
ORDER BY merged_rows DESC;

\echo 'B1. Conflicts by catalogs involved'
SELECT catalogs, count(*) AS conflicts
FROM (
    SELECT string_agg(DISTINCT array_to_string(catalogs, '+'), ' vs '
                      ORDER BY array_to_string(catalogs, '+')) AS catalogs
    FROM clean.prices
    GROUP BY store_id, product_name, presentation, brand, category, price_date
    HAVING count(DISTINCT price) > 1
) AS c
GROUP BY catalogs
ORDER BY conflicts DESC;

\echo 'B2. In PACIC vs other conflicts, is the PACIC price lower?'
WITH pairs AS (
    SELECT store_id, product_name, presentation, brand, category, price_date,
           min(price) FILTER (WHERE catalogs = ARRAY['PACIC']) AS pacic_price,
           min(price) FILTER (WHERE NOT is_pacic)              AS other_price
    FROM clean.prices
    GROUP BY store_id, product_name, presentation, brand, category, price_date
    HAVING count(DISTINCT price) > 1
)
SELECT
    count(*)                                          AS pacic_vs_other_conflicts,
    count(*) FILTER (WHERE pacic_price < other_price) AS pacic_cheaper,
    count(*) FILTER (WHERE pacic_price > other_price) AS pacic_more_expensive,
    round(avg((other_price - pacic_price) / other_price) * 100, 1) AS avg_pct_difference
FROM pairs
WHERE pacic_price IS NOT NULL AND other_price IS NOT NULL;

\echo 'B3. Ten examples'
SELECT product_name, presentation, chain, price_date,
       string_agg(array_to_string(catalogs, '+') || ': ' || price, ' | ' ORDER BY price) AS prices
FROM clean.prices
GROUP BY store_id, product_name, presentation, brand, category, price_date, chain
HAVING count(DISTINCT price) > 1
ORDER BY product_name
LIMIT 10;

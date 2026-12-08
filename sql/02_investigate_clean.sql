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
           min(price) FILTER (WHERE catalogs = ARRAY['pacic']) AS pacic_price,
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

-- ---------------------------------------------------------------------------
-- Added after loading all 2026 files: merged duplicates (85,814) did not
-- equal rows in several catalogs (85,682). Where do the other 132 come from?
-- ---------------------------------------------------------------------------

\echo 'C1. Exact duplicate rows in raw (identical in every column, catalog included)'
SELECT source_file, sum(n - 1) AS extra_identical_rows
FROM (
    SELECT source_file, count(*) AS n
    FROM raw.prices
    GROUP BY producto, presentacion, marca, categoria, catalogo, precio, fecha_registro,
             cadena_comercial, giro, nombre_comercial, direccion, estado,
             municipio, latitud, longitud, source_file
    HAVING count(*) > 1
) AS d
GROUP BY source_file
ORDER BY source_file;

\echo 'C2. Clean rows that merged three or more catalogs'
SELECT cardinality(catalogs) AS catalogs_merged, count(*) AS clean_rows
FROM clean.prices
WHERE cardinality(catalogs) > 1
GROUP BY 1
ORDER BY 1;

-- ---------------------------------------------------------------------------
-- 4,481 distinct stores across 9 fortnights, but only ~1,800 per fortnight.
-- ---------------------------------------------------------------------------

\echo 'D. In how many fortnights does each store appear?'
SELECT fortnights, count(*) AS stores
FROM (
    SELECT store_id, count(DISTINCT source_file) AS fortnights
    FROM clean.prices
    GROUP BY store_id
) AS s
GROUP BY fortnights
ORDER BY fortnights;

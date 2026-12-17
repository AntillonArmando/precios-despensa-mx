-- Clean layer: decoded, repaired, typed, normalized and deduplicated prices.
-- Rebuilt from scratch on every run, so running it twice gives the same result.
-- See docs/architecture.md for the reasoning behind each step.
-- This file is ASCII on purpose: non-ASCII characters are written with chr().

-- unaccent() removes accents. Used for the store key and catalog names.
CREATE EXTENSION IF NOT EXISTS unaccent;

CREATE SCHEMA IF NOT EXISTS clean;

BEGIN;

-- ===========================================================================
-- Step 0a: fix files with a broken encoding (January and February 2026).
--
-- In those files ALL text was stored in uppercase CP850, read as Latin-1 and
-- then title-cased, so 'JUAREZ' with an accent became 'Ju' || chr(181) || 'rez'.
-- The damage follows a fixed rule, so it can be decoded, not guessed:
--   chr(181) -> a acute   chr(924) -> A acute   chr(224) -> o acute
--   chr(192) -> O acute   chr(246) -> i acute   chr(214) -> I acute
--   chr(144) -> e acute   chr(233) -> u acute   chr(201) -> U acute
--   chr(165) -> n tilde   chr(154) -> u umlaut  chr(173) -> inverted !
--   chr(248) -> degree sign
-- Validated: 84%-96% of the decoded values appear verbatim in May/July files.
-- A file is treated as broken only if it contains the marker characters,
-- so a clean file (where an e acute is a real e acute) is never touched.
-- ===========================================================================

CREATE OR REPLACE FUNCTION clean.fix_cp850(t text) RETURNS text
LANGUAGE sql IMMUTABLE AS $fn$
    SELECT translate(
        t,
        chr(181) || chr(924) || chr(224) || chr(192) || chr(246) || chr(214) || chr(144)
            || chr(233) || chr(201) || chr(165) || chr(154) || chr(173) || chr(248),
        chr(225) || chr(193) || chr(243) || chr(211) || chr(237) || chr(205) || chr(233)
            || chr(250) || chr(218) || chr(241) || chr(252) || chr(161) || chr(176)
    )
$fn$;

-- Files with the broken encoding: they contain the marker characters.
CREATE TEMP TABLE cp850_files AS
SELECT DISTINCT source_file
FROM raw.prices
WHERE strpos(producto, chr(181)) > 0
   OR strpos(producto, chr(144)) > 0
   OR strpos(producto, chr(165)) > 0
   OR strpos(municipio, chr(181)) > 0;

-- raw with every text column decoded where needed (one pass, reused below).
CREATE TEMP TABLE decoded AS
SELECT
    r.*,
    (c.source_file IS NOT NULL) AS encoding_fixed,
    CASE WHEN c.source_file IS NULL THEN r.producto         ELSE clean.fix_cp850(r.producto)         END AS producto_d,
    CASE WHEN c.source_file IS NULL THEN r.presentacion     ELSE clean.fix_cp850(r.presentacion)     END AS presentacion_d,
    CASE WHEN c.source_file IS NULL THEN r.marca            ELSE clean.fix_cp850(r.marca)            END AS marca_d,
    CASE WHEN c.source_file IS NULL THEN r.categoria        ELSE clean.fix_cp850(r.categoria)        END AS categoria_d,
    CASE WHEN c.source_file IS NULL THEN r.catalogo         ELSE clean.fix_cp850(r.catalogo)         END AS catalogo_d,
    CASE WHEN c.source_file IS NULL THEN r.cadena_comercial ELSE clean.fix_cp850(r.cadena_comercial) END AS cadena_d,
    CASE WHEN c.source_file IS NULL THEN r.giro             ELSE clean.fix_cp850(r.giro)             END AS giro_d,
    CASE WHEN c.source_file IS NULL THEN r.nombre_comercial ELSE clean.fix_cp850(r.nombre_comercial) END AS nombre_comercial_d,
    CASE WHEN c.source_file IS NULL THEN r.direccion        ELSE clean.fix_cp850(r.direccion)        END AS direccion_d,
    CASE WHEN c.source_file IS NULL THEN r.estado           ELSE clean.fix_cp850(r.estado)           END AS estado_d,
    CASE WHEN c.source_file IS NULL THEN r.municipio        ELSE clean.fix_cp850(r.municipio)        END AS municipio_d
FROM raw.prices AS r
LEFT JOIN cp850_files AS c USING (source_file);

-- ===========================================================================
-- Step 0b: repair text where accented letters arrived as '?'.
--
-- In some fortnights (mostly June 2026) accented letters arrived as '?':
-- 'Coyoac?n'. A '?' cannot be guessed, but other files contain the same
-- values written correctly. For every damaged value we look for reference
-- values (same column, no '?', with accents, after step 0a) that match it
-- with each '?' standing for exactly one character.
--   - exactly one candidate  -> repaired
--   - zero or several        -> left as is, and counted in the checks
-- Nothing is invented: every repair comes from a value seen in the data.
-- ===========================================================================

DROP TABLE IF EXISTS clean.text_repairs;

CREATE TABLE clean.text_repairs AS
WITH all_values AS (
    SELECT DISTINCT v.column_name, v.value
    FROM decoded AS r
    CROSS JOIN LATERAL (
        VALUES ('producto', r.producto_d), ('presentacion', r.presentacion_d),
               ('marca', r.marca_d), ('categoria', r.categoria_d), ('giro', r.giro_d),
               ('nombre_comercial', r.nombre_comercial_d), ('direccion', r.direccion_d),
               ('municipio', r.municipio_d)
    ) AS v (column_name, value)
    WHERE v.value IS NOT NULL
),
damaged AS (
    SELECT column_name, value
    FROM all_values
    WHERE strpos(value, '?') > 0
),
reference AS (
    -- Correct values: no '?', and at least one non-ASCII character
    -- (the accent that the damaged copy lost).
    SELECT column_name, value
    FROM all_values
    WHERE strpos(value, '?') = 0
      AND value ~ '[^[:ascii:]]'
),
candidates AS (
    SELECT
        d.column_name,
        d.value       AS original,
        r.value       AS candidate
    FROM damaged AS d
    JOIN reference AS r
      ON r.column_name = d.column_name
     AND length(r.value) = length(d.value)
     -- LIKE pattern: escape LIKE's own wildcards, then '?' -> '_' (one character)
     AND r.value LIKE replace(replace(replace(replace(
             d.value, '\', '\\'), '%', '\%'), '_', '\_'), '?', '_')
)
SELECT
    d.column_name,
    d.value                                      AS original,
    CASE WHEN count(c.candidate) = 1 THEN min(c.candidate) END AS repaired,
    count(c.candidate)                           AS candidates,
    CASE count(c.candidate)
        WHEN 0 THEN 'no_match'
        WHEN 1 THEN 'repaired'
        ELSE 'ambiguous'
    END                                          AS status
FROM damaged AS d
LEFT JOIN candidates AS c
  ON c.column_name = d.column_name AND c.original = d.value
GROUP BY d.column_name, d.value;

-- Lookup table used below: only the values we could repair.
CREATE TEMP TABLE repair_map AS
SELECT column_name, original, repaired
FROM clean.text_repairs
WHERE status = 'repaired';

CREATE INDEX ON repair_map (column_name, original);

-- ===========================================================================
-- Lookup tables: compute expensive text normalization once per DISTINCT
-- value instead of once per row. 5.3M rows share a few thousand stores and a
-- handful of catalogs, so unaccent()/regexp_replace()/md5() on every row
-- repeated the same work millions of times (profiled: ~240 s).
-- ===========================================================================

-- One row per distinct store, keyed by the decoded (pre-repair) text.
-- Keys use coalesce(x, '') because '=' never matches NULL to NULL; the
-- store key formula already treats NULL and '' the same, so this is exact.
-- store_id: same rule as scripts/validate_store_key.py, built from the
-- REPAIRED text (each column lowercased, without accents and extra spaces,
-- joined with '|').
CREATE TEMP TABLE store_keys AS
WITH stores AS (
    SELECT DISTINCT
        coalesce(cadena_d, '')           AS k_cadena,
        coalesce(nombre_comercial_d, '') AS k_nombre,
        coalesce(direccion_d, '')        AS k_direccion,
        coalesce(municipio_d, '')        AS k_municipio,
        coalesce(estado_d, '')           AS k_estado
    FROM decoded
)
SELECT
    s.k_cadena, s.k_nombre, s.k_direccion, s.k_municipio, s.k_estado,
    left(md5(
        concat_ws('|',
            regexp_replace(lower(unaccent(btrim(s.k_cadena))),                           '\s+', ' ', 'g'),
            regexp_replace(lower(unaccent(btrim(coalesce(m6.repaired, s.k_nombre)))),    '\s+', ' ', 'g'),
            regexp_replace(lower(unaccent(btrim(coalesce(m7.repaired, s.k_direccion)))), '\s+', ' ', 'g'),
            regexp_replace(lower(unaccent(btrim(coalesce(m8.repaired, s.k_municipio)))), '\s+', ' ', 'g'),
            regexp_replace(lower(unaccent(btrim(s.k_estado))),                           '\s+', ' ', 'g')
        )
    ), 12) AS store_id
FROM stores AS s
LEFT JOIN repair_map AS m6 ON m6.column_name = 'nombre_comercial' AND m6.original = s.k_nombre
LEFT JOIN repair_map AS m7 ON m7.column_name = 'direccion'        AND m7.original = s.k_direccion
LEFT JOIN repair_map AS m8 ON m8.column_name = 'municipio'        AND m8.original = s.k_municipio;

-- Catalog names differ between files ('Basicos' vs the accented form,
-- 'Pacic' vs 'PACIC'). Normalized once per distinct value: lowercase, no accents.
CREATE TEMP TABLE catalog_map AS
SELECT DISTINCT catalogo_d, lower(unaccent(btrim(catalogo_d))) AS catalog
FROM decoded
WHERE catalogo_d IS NOT NULL;

ANALYZE store_keys;
ANALYZE catalog_map;

-- ===========================================================================
-- Steps 1-3: build clean.prices.
-- ===========================================================================

DROP TABLE IF EXISTS clean.prices;

CREATE TABLE clean.prices AS
WITH repaired AS (
    SELECT
        f.*,
        sk.store_id,
        cm.catalog                                  AS catalog_n,
        coalesce(m1.repaired, f.producto_d)         AS producto_r,
        coalesce(m2.repaired, f.presentacion_d)     AS presentacion_r,
        coalesce(m3.repaired, f.marca_d)            AS marca_r,
        coalesce(m4.repaired, f.categoria_d)        AS categoria_r,
        coalesce(m5.repaired, f.giro_d)             AS giro_r,
        coalesce(m6.repaired, f.nombre_comercial_d) AS nombre_comercial_r,
        coalesce(m7.repaired, f.direccion_d)        AS direccion_r,
        coalesce(m8.repaired, f.municipio_d)        AS municipio_r,
        (m1.repaired IS NOT NULL OR m2.repaired IS NOT NULL OR m3.repaired IS NOT NULL
         OR m4.repaired IS NOT NULL OR m5.repaired IS NOT NULL OR m6.repaired IS NOT NULL
         OR m7.repaired IS NOT NULL OR m8.repaired IS NOT NULL) AS text_repaired
    FROM decoded AS f
    LEFT JOIN repair_map AS m1 ON m1.column_name = 'producto'         AND m1.original = f.producto_d
    LEFT JOIN repair_map AS m2 ON m2.column_name = 'presentacion'     AND m2.original = f.presentacion_d
    LEFT JOIN repair_map AS m3 ON m3.column_name = 'marca'            AND m3.original = f.marca_d
    LEFT JOIN repair_map AS m4 ON m4.column_name = 'categoria'        AND m4.original = f.categoria_d
    LEFT JOIN repair_map AS m5 ON m5.column_name = 'giro'             AND m5.original = f.giro_d
    LEFT JOIN repair_map AS m6 ON m6.column_name = 'nombre_comercial' AND m6.original = f.nombre_comercial_d
    LEFT JOIN repair_map AS m7 ON m7.column_name = 'direccion'        AND m7.original = f.direccion_d
    LEFT JOIN repair_map AS m8 ON m8.column_name = 'municipio'        AND m8.original = f.municipio_d
    LEFT JOIN store_keys AS sk
           ON sk.k_cadena    = coalesce(f.cadena_d, '')
          AND sk.k_nombre    = coalesce(f.nombre_comercial_d, '')
          AND sk.k_direccion = coalesce(f.direccion_d, '')
          AND sk.k_municipio = coalesce(f.municipio_d, '')
          AND sk.k_estado    = coalesce(f.estado_d, '')
    LEFT JOIN catalog_map AS cm ON cm.catalogo_d = f.catalogo_d
),
typed AS (
    -- Step 1: convert text to real types.
    -- A value that does not match the expected pattern becomes NULL
    -- instead of breaking the build. NULLs are counted in the checks.
    SELECT
        producto_r                                 AS product_name,
        presentacion_r                             AS presentation,
        NULLIF(marca_r, 'S/M')                     AS brand,  -- 'S/M' = no brand
        categoria_r                                AS category,
        catalog_n                                  AS catalog,  -- normalized in catalog_map
        CASE WHEN precio ~ '^[0-9]+(\.[0-9]+)?$'
             THEN precio::numeric(12, 2) END       AS price,
        CASE WHEN fecha_registro ~ '^\d{4}-\d{2}-\d{2}$'
             THEN fecha_registro::date END         AS price_date,
        cadena_d                                   AS chain,
        giro_r                                     AS store_type,
        nombre_comercial_r                         AS store_name,
        direccion_r                                AS address,
        estado_d                                   AS state,
        municipio_r                                AS municipality,
        CASE WHEN latitud ~ '^-?[0-9]+(\.[0-9]+)?$'
             THEN latitud::numeric(9, 6) END       AS latitude,
        CASE WHEN longitud ~ '^-?[0-9]+(\.[0-9]+)?$'
             THEN longitud::numeric(9, 6) END      AS longitude,
        -- Step 2: store key, computed once per distinct store in store_keys.
        store_id,
        encoding_fixed,
        text_repaired,
        source_file
    FROM repaired
)
-- Step 3: deduplicate.
-- Rows identical except for the catalog become one row; the catalogs array
-- keeps every catalog the price appeared in. Rows identical in everything
-- (a few in May and June) also collapse into one row.
-- Conflicts (same product, store and date with DIFFERENT prices) are not
-- duplicates: both prices were observed, so both rows are kept.
-- They are resolved in the analytics layer (median + has_conflict flag).
SELECT
    product_name,
    presentation,
    brand,
    category,
    array_agg(DISTINCT catalog ORDER BY catalog) AS catalogs,
    bool_or(catalog = 'pacic')                   AS is_pacic,
    price,
    price_date,
    store_id,
    chain,
    store_type,
    store_name,
    address,
    state,
    municipality,
    latitude,
    longitude,
    bool_or(encoding_fixed)                      AS encoding_fixed,
    bool_or(text_repaired)                       AS text_repaired,
    source_file
FROM typed
GROUP BY
    product_name, presentation, brand, category, price, price_date,
    store_id, chain, store_type, store_name, address, state, municipality,
    latitude, longitude, source_file;

-- Safety net: the same price can never appear twice.
-- NULLS NOT DISTINCT: two NULL brands count as equal (by default SQL treats
-- every NULL as different, which would let duplicates through).
CREATE UNIQUE INDEX uq_clean_prices
    ON clean.prices (store_id, product_name, presentation, brand, category, price_date, price)
    NULLS NOT DISTINCT;

CREATE INDEX idx_clean_prices_product ON clean.prices (product_name, presentation);
CREATE INDEX idx_clean_prices_state   ON clean.prices (state);

COMMIT;

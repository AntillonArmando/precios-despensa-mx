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

-- Every distinct raw text value, decoded once.
-- 5.3M rows hold only ~13 thousand distinct texts in these columns, so the
-- work is done per distinct value, not per row. (An earlier version copied
-- every row into a temp table, ~3.5 GB and ~150 s.)
-- is_cp850 is part of the key: the same raw text means different things in a
-- broken file (decode it) and in a clean file (keep it).
CREATE TEMP TABLE value_map AS
WITH raw_values AS (
    SELECT DISTINCT
        (c.source_file IS NOT NULL) AS is_cp850,
        v.column_name,
        v.raw_value
    FROM raw.prices AS r
    LEFT JOIN cp850_files AS c USING (source_file)
    CROSS JOIN LATERAL (
        VALUES ('producto', r.producto), ('presentacion', r.presentacion),
               ('marca', r.marca), ('categoria', r.categoria), ('catalogo', r.catalogo),
               ('cadena', r.cadena_comercial), ('giro', r.giro),
               ('nombre_comercial', r.nombre_comercial), ('direccion', r.direccion),
               ('estado', r.estado), ('municipio', r.municipio)
    ) AS v (column_name, raw_value)
    WHERE v.raw_value IS NOT NULL
)
SELECT
    is_cp850,
    column_name,
    raw_value,
    CASE WHEN is_cp850 THEN clean.fix_cp850(raw_value) ELSE raw_value END AS decoded_value
FROM raw_values;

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
    -- Distinct decoded values of the columns we repair.
    SELECT DISTINCT column_name, decoded_value AS value
    FROM value_map
    WHERE column_name IN ('producto', 'presentacion', 'marca', 'categoria', 'giro',
                          'nombre_comercial', 'direccion', 'municipio')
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
-- Lookup tables: every expensive text operation runs once per DISTINCT value.
-- ===========================================================================

-- Final text for every raw value: decoded (step 0a), then repaired (step 0b).
-- Columns that are not repaired (catalogo, cadena, estado) are only decoded.
CREATE TEMP TABLE final_map AS
SELECT
    v.is_cp850,
    v.column_name,
    v.raw_value,
    coalesce(m.repaired, v.decoded_value) AS final_value,
    (m.repaired IS NOT NULL)              AS was_repaired
FROM value_map AS v
LEFT JOIN repair_map AS m
       ON m.column_name = v.column_name AND m.original = v.decoded_value;

ANALYZE final_map;

-- One row per distinct store, keyed by its raw text.
-- Keys use coalesce(x, '') because '=' never matches NULL to NULL; the store
-- key formula already treats NULL and '' the same, so this is exact.
-- store_id: same rule as scripts/validate_store_key.py, built from the FINAL
-- (decoded and repaired) text: each column lowercased, without accents and
-- extra spaces, joined with '|'.
CREATE TEMP TABLE store_keys AS
WITH stores AS (
    SELECT DISTINCT
        (c.source_file IS NOT NULL)        AS is_cp850,
        coalesce(r.cadena_comercial, '')   AS k_cadena,
        coalesce(r.nombre_comercial, '')   AS k_nombre,
        coalesce(r.direccion, '')          AS k_direccion,
        coalesce(r.municipio, '')          AS k_municipio,
        coalesce(r.estado, '')             AS k_estado
    FROM raw.prices AS r
    LEFT JOIN cp850_files AS c USING (source_file)
)
SELECT
    s.is_cp850, s.k_cadena, s.k_nombre, s.k_direccion, s.k_municipio, s.k_estado,
    left(md5(
        concat_ws('|',
            regexp_replace(lower(unaccent(btrim(coalesce(fc.final_value, '')))), '\s+', ' ', 'g'),
            regexp_replace(lower(unaccent(btrim(coalesce(fn.final_value, '')))), '\s+', ' ', 'g'),
            regexp_replace(lower(unaccent(btrim(coalesce(fd.final_value, '')))), '\s+', ' ', 'g'),
            regexp_replace(lower(unaccent(btrim(coalesce(fm.final_value, '')))), '\s+', ' ', 'g'),
            regexp_replace(lower(unaccent(btrim(coalesce(fe.final_value, '')))), '\s+', ' ', 'g')
        )
    ), 12) AS store_id
FROM stores AS s
LEFT JOIN final_map AS fc ON fc.is_cp850 = s.is_cp850 AND fc.column_name = 'cadena'           AND fc.raw_value = s.k_cadena
LEFT JOIN final_map AS fn ON fn.is_cp850 = s.is_cp850 AND fn.column_name = 'nombre_comercial' AND fn.raw_value = s.k_nombre
LEFT JOIN final_map AS fd ON fd.is_cp850 = s.is_cp850 AND fd.column_name = 'direccion'        AND fd.raw_value = s.k_direccion
LEFT JOIN final_map AS fm ON fm.is_cp850 = s.is_cp850 AND fm.column_name = 'municipio'        AND fm.raw_value = s.k_municipio
LEFT JOIN final_map AS fe ON fe.is_cp850 = s.is_cp850 AND fe.column_name = 'estado'           AND fe.raw_value = s.k_estado;

-- Catalog names differ between files ('Basicos' vs the accented form,
-- 'Pacic' vs 'PACIC'). Normalized once per distinct value: lowercase, no accents.
CREATE TEMP TABLE catalog_map AS
SELECT DISTINCT final_value AS catalogo_d, lower(unaccent(btrim(final_value))) AS catalog
FROM final_map
WHERE column_name = 'catalogo';

ANALYZE store_keys;
ANALYZE catalog_map;

-- ===========================================================================
-- Steps 1-3: build clean.prices.
-- ===========================================================================

DROP TABLE IF EXISTS clean.prices;

CREATE TABLE clean.prices AS
WITH repaired AS (
    -- Raw rows plus their final text, looked up in final_map (no row copy).
    SELECT
        f.precio,
        f.fecha_registro,
        f.latitud,
        f.longitud,
        f.source_file,
        f.is_cp850       AS encoding_fixed,
        sk.store_id,
        cm.catalog       AS catalog_n,
        fp.final_value  AS producto_r,
        fpr.final_value AS presentacion_r,
        fma.final_value AS marca_r,
        fca.final_value AS categoria_r,
        fgi.final_value AS giro_r,
        fno.final_value AS nombre_comercial_r,
        fdi.final_value AS direccion_r,
        fmu.final_value AS municipio_r,
        fcd.final_value AS cadena_d,
        fes.final_value AS estado_d,
        fcl.final_value AS catalogo_d,
        (coalesce(fp.was_repaired, false)
         OR coalesce(fpr.was_repaired, false)
         OR coalesce(fma.was_repaired, false)
         OR coalesce(fca.was_repaired, false)
         OR coalesce(fgi.was_repaired, false)
         OR coalesce(fno.was_repaired, false)
         OR coalesce(fdi.was_repaired, false)
         OR coalesce(fmu.was_repaired, false)) AS text_repaired
    FROM (
        SELECT r.*, (c.source_file IS NOT NULL) AS is_cp850
        FROM raw.prices AS r
        LEFT JOIN cp850_files AS c USING (source_file)
    ) AS f
    LEFT JOIN final_map AS fp  ON fp.is_cp850 = f.is_cp850 AND fp.column_name = 'producto' AND fp.raw_value = f.producto
    LEFT JOIN final_map AS fpr ON fpr.is_cp850 = f.is_cp850 AND fpr.column_name = 'presentacion' AND fpr.raw_value = f.presentacion
    LEFT JOIN final_map AS fma ON fma.is_cp850 = f.is_cp850 AND fma.column_name = 'marca' AND fma.raw_value = f.marca
    LEFT JOIN final_map AS fca ON fca.is_cp850 = f.is_cp850 AND fca.column_name = 'categoria' AND fca.raw_value = f.categoria
    LEFT JOIN final_map AS fgi ON fgi.is_cp850 = f.is_cp850 AND fgi.column_name = 'giro' AND fgi.raw_value = f.giro
    LEFT JOIN final_map AS fno ON fno.is_cp850 = f.is_cp850 AND fno.column_name = 'nombre_comercial' AND fno.raw_value = f.nombre_comercial
    LEFT JOIN final_map AS fdi ON fdi.is_cp850 = f.is_cp850 AND fdi.column_name = 'direccion' AND fdi.raw_value = f.direccion
    LEFT JOIN final_map AS fmu ON fmu.is_cp850 = f.is_cp850 AND fmu.column_name = 'municipio' AND fmu.raw_value = f.municipio
    LEFT JOIN final_map AS fcd ON fcd.is_cp850 = f.is_cp850 AND fcd.column_name = 'cadena' AND fcd.raw_value = f.cadena_comercial
    LEFT JOIN final_map AS fes ON fes.is_cp850 = f.is_cp850 AND fes.column_name = 'estado' AND fes.raw_value = f.estado
    LEFT JOIN final_map AS fcl ON fcl.is_cp850 = f.is_cp850 AND fcl.column_name = 'catalogo' AND fcl.raw_value = f.catalogo
    LEFT JOIN store_keys AS sk
           ON sk.is_cp850    = f.is_cp850
          AND sk.k_cadena    = coalesce(f.cadena_comercial, '')
          AND sk.k_nombre    = coalesce(f.nombre_comercial, '')
          AND sk.k_direccion = coalesce(f.direccion, '')
          AND sk.k_municipio = coalesce(f.municipio, '')
          AND sk.k_estado    = coalesce(f.estado, '')
    LEFT JOIN catalog_map AS cm ON cm.catalogo_d = fcl.final_value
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

-- Clean layer: typed, normalized and deduplicated prices.
-- Rebuilt from scratch on every run, so running it twice gives the same result.
-- See docs/architecture.md for the reasoning behind each step.

-- unaccent() removes accents. Used to build a stable store key.
CREATE EXTENSION IF NOT EXISTS unaccent;

CREATE SCHEMA IF NOT EXISTS clean;

BEGIN;

DROP TABLE IF EXISTS clean.prices;

CREATE TABLE clean.prices AS
WITH typed AS (
    -- Step 1: convert text to real types.
    -- A value that does not match the expected pattern becomes NULL
    -- instead of breaking the build. NULLs are counted in the checks.
    SELECT
        producto                                   AS product_name,
        presentacion                               AS presentation,
        NULLIF(marca, 'S/M')                       AS brand,  -- 'S/M' = no brand
        categoria                                  AS category,
        catalogo,
        CASE WHEN precio ~ '^[0-9]+(\.[0-9]+)?$'
             THEN precio::numeric(12, 2) END       AS price,
        CASE WHEN fecha_registro ~ '^\d{4}-\d{2}-\d{2}$'
             THEN fecha_registro::date END         AS price_date,
        cadena_comercial                           AS chain,
        giro                                       AS store_type,
        nombre_comercial                           AS store_name,
        direccion                                  AS address,
        estado                                     AS state,
        municipio                                  AS municipality,
        CASE WHEN latitud ~ '^-?[0-9]+(\.[0-9]+)?$'
             THEN latitud::numeric(9, 6) END       AS latitude,
        CASE WHEN longitud ~ '^-?[0-9]+(\.[0-9]+)?$'
             THEN longitud::numeric(9, 6) END      AS longitude,
        -- Step 2: store key. Same rule as scripts/validate_store_key.py:
        -- each column lowercased, without accents and extra spaces, joined with '|'.
        left(md5(
            concat_ws('|',
                regexp_replace(lower(unaccent(btrim(coalesce(cadena_comercial, '')))), '\s+', ' ', 'g'),
                regexp_replace(lower(unaccent(btrim(coalesce(nombre_comercial, '')))), '\s+', ' ', 'g'),
                regexp_replace(lower(unaccent(btrim(coalesce(direccion, '')))),        '\s+', ' ', 'g'),
                regexp_replace(lower(unaccent(btrim(coalesce(municipio, '')))),        '\s+', ' ', 'g'),
                regexp_replace(lower(unaccent(btrim(coalesce(estado, '')))),           '\s+', ' ', 'g')
            )
        ), 12)                                     AS store_id,
        source_file
    FROM raw.prices
)
-- Step 3: deduplicate across catalogs.
-- Rows identical except for the catalog become one row.
-- Conflicts (same product, store and date with DIFFERENT prices) are not
-- duplicates: both prices were observed, so both rows are kept.
-- They are resolved in the analytics layer (median + has_conflict flag).
SELECT
    product_name,
    presentation,
    brand,
    category,
    -- Every catalog the price appeared in. Nothing is dropped:
    -- a price in two catalogs keeps both, e.g. {Basicos,PACIC}.
    array_agg(DISTINCT catalogo ORDER BY catalogo) AS catalogs,
    bool_or(catalogo = 'PACIC')                    AS is_pacic,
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

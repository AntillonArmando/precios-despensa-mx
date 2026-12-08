-- Analytics layer: a star schema built from clean.prices.
--
--                 dim_product -- basket_v1
--                      |
--   dim_date --- fact_price --- dim_store
--
-- Rebuilt from scratch on every run, so running it twice gives the same result.
-- Text is matched without accents (unaccent) so this file stays ASCII.

BEGIN;

DROP SCHEMA IF EXISTS analytics CASCADE;
CREATE SCHEMA analytics;

-- ---------------------------------------------------------------------------
-- dim_store: one row per store.
-- ---------------------------------------------------------------------------
CREATE TABLE analytics.dim_store AS
SELECT DISTINCT ON (store_id)
    store_id,
    chain,
    store_name,
    store_type,
    address,
    municipality,
    state,
    latitude,
    longitude
FROM clean.prices
ORDER BY store_id, price_date DESC;  -- if details ever change, keep the latest

ALTER TABLE analytics.dim_store ADD PRIMARY KEY (store_id);

-- ---------------------------------------------------------------------------
-- dim_product: one row per product (name + presentation + brand + category).
-- product_id is a short hash of those four values, like store_id.
-- ---------------------------------------------------------------------------
CREATE TABLE analytics.dim_product AS
SELECT DISTINCT
    left(md5(concat_ws('|', product_name, presentation, coalesce(brand, ''), category)), 12)
        AS product_id,
    product_name,
    presentation,
    brand,
    category
FROM clean.prices;

ALTER TABLE analytics.dim_product ADD PRIMARY KEY (product_id);

-- ---------------------------------------------------------------------------
-- dim_date: one row per day, with the fortnight Profeco publishes by.
-- ---------------------------------------------------------------------------
CREATE TABLE analytics.dim_date AS
SELECT
    d::date                                       AS price_date,
    extract(year  FROM d)::int                    AS year,
    extract(month FROM d)::int                    AS month,
    to_char(d, 'YYYY-MM')
        || CASE WHEN extract(day FROM d) <= 15 THEN '-Q1' ELSE '-Q2' END
                                                  AS fortnight,
    extract(isodow FROM d)::int                   AS day_of_week   -- 1 = Monday
FROM generate_series(
    (SELECT min(price_date) FROM clean.prices),
    (SELECT max(price_date) FROM clean.prices),
    interval '1 day'
) AS d;

ALTER TABLE analytics.dim_date ADD PRIMARY KEY (price_date);

-- ---------------------------------------------------------------------------
-- basket_v1: the 15 products of the v1 basket, with every exact spelling
-- found in the data. Matching ignores case and accents, because Profeco does
-- not always write a presentation the same way (May 2026: 'Roatan' with a
-- capital R). basket_item is the one name per product; an item can map to
-- several spellings. Any brand counts. To change the basket, change only this table.
-- ---------------------------------------------------------------------------
CREATE TABLE analytics.basket_v1 AS
SELECT DISTINCT b.product_name AS basket_item, p.product_name, p.presentation
FROM analytics.dim_product AS p
JOIN (
    VALUES
        ('Huevo',                   'Paquete C/18 Blanco'),
        ('Leche Ultrapasteurizada', 'Caja 1 Lt. Entera'),
        ('Tortilla de Maiz',        '1 Kg. Granel'),
        ('Frijol',                  'Bolsa 900 Gr. Pinto'),
        ('Arroz',                   'Bolsa 900 Gr. Super Extra'),
        ('Aceite',                  'Botella 850 Ml. Vegetal'),
        ('Azucar',                  'Bolsa Plastico 900 Gr. Estandar'),
        ('Pasta para Sopa',         'Paquete 200 Gr. Spaghetti No. 5'),
        ('Pan de Caja',             'Paquete Grande 620 Gr. Rebanado Blanco'),
        ('Atun',                    'Lata 130 Gr. Aleta Amarilla en Hojuelas en Agua'),
        ('Carne Pollo',             '1 Kg. Granel. Entero'),
        ('Jitomate',                '1 Kg. Granel. Saladette/huaje o Tomate Saladette/huaje'),
        ('Cebolla',                 '1 Kg. Granel. Blanca Sin Rabo'),
        ('Papa',                    '1 Kg. Granel. Alfa/blanca'),
        ('Platano',                 '1 Kg. Granel. Tabasco/chiapas/roatan/portalimon')
) AS b (product_name, presentation)
  ON lower(unaccent(p.product_name)) = lower(b.product_name)
 AND lower(unaccent(p.presentation)) = lower(b.presentation);

ALTER TABLE analytics.basket_v1 ADD PRIMARY KEY (product_name, presentation);

-- ---------------------------------------------------------------------------
-- fact_price: one price per product, per store, per day.
-- Price conflicts are resolved here: the median of the observed prices,
-- flagged with has_conflict. See docs/architecture.md, "Price conflicts".
-- ---------------------------------------------------------------------------
CREATE TABLE analytics.fact_price AS
SELECT
    p.store_id,
    left(md5(concat_ws('|', p.product_name, p.presentation, coalesce(p.brand, ''), p.category)), 12)
                                                    AS product_id,
    p.price_date,
    (percentile_cont(0.5) WITHIN GROUP (ORDER BY p.price))::numeric(12, 2)
                                                    AS price_mxn,
    count(*)::int                                   AS observations,
    count(DISTINCT p.price) > 1                     AS has_conflict,
    bool_or(p.is_pacic)                             AS is_pacic,
    -- In scope for "groceries" if any of its catalogs is in scope (decision 1)
    bool_or(EXISTS (
        SELECT 1 FROM unnest(p.catalogs) AS c
        WHERE c IN ('basicos', 'frutas y legumbres', 'mercados',
                    'pescados y mariscos', 'pacic')  -- normalized in clean
    ))                                              AS is_grocery
FROM clean.prices AS p
GROUP BY 1, 2, 3;

-- Primary key = the grain. Foreign keys = every price points to a real
-- store, product and date (referential integrity).
ALTER TABLE analytics.fact_price
    ADD PRIMARY KEY (store_id, product_id, price_date),
    ADD FOREIGN KEY (store_id)   REFERENCES analytics.dim_store (store_id),
    ADD FOREIGN KEY (product_id) REFERENCES analytics.dim_product (product_id),
    ADD FOREIGN KEY (price_date) REFERENCES analytics.dim_date (price_date);

COMMIT;

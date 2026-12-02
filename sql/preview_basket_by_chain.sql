-- Preview: which chain has the cheapest v1 basket in Mexico City?
-- A first answer straight from the clean layer, before building analytics.
-- Rules:
--   - Price of a product in a chain = median of all its observed prices.
--   - Only chains that sell ALL 15 products are ranked (otherwise the
--     total is not comparable).
-- Text is matched without accents (unaccent) so this file stays ASCII.

CREATE TEMP VIEW chain_product AS
WITH basket (product_name, presentation) AS (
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
),
basket_prices AS (
    SELECT p.chain, b.product_name, p.price
    FROM clean.prices AS p
    JOIN basket AS b
      ON unaccent(p.product_name) = b.product_name
     AND unaccent(p.presentation) = b.presentation
    WHERE unaccent(p.state) = 'Ciudad de Mexico'
      AND EXISTS (
          SELECT 1 FROM unnest(p.catalogs) AS c
          WHERE unaccent(c) IN ('Basicos', 'Frutas y Legumbres', 'Mercados',
                                'Pescados y Mariscos', 'PACIC')
      )
),
chain_product AS (
    SELECT chain, product_name,
           percentile_cont(0.5) WITHIN GROUP (ORDER BY price) AS median_price
    FROM basket_prices
    GROUP BY chain, product_name
)
SELECT * FROM chain_product;

\echo 'Cheapest full basket by chain (chains with all 15 products)'
SELECT
    chain,
    count(*)                              AS products_found,
    round(sum(median_price)::numeric, 2)  AS basket_total
FROM chain_product
GROUP BY chain
HAVING count(*) = 15
ORDER BY basket_total;

\echo 'Coverage: how many of the 15 products each chain sells (top 10)'
SELECT chain, count(*) AS products_found
FROM chain_product
GROUP BY chain
ORDER BY products_found DESC, chain
LIMIT 10;

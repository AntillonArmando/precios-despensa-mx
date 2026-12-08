-- Investigation: why does the basket miss a product in some fortnights?
-- (May 2026 found 14 of 15 products: the banana presentation was written
-- with capital letters. Fixed by matching the basket without case or accents.)

CREATE TEMP VIEW cdmx_found AS
SELECT DISTINCT dd.fortnight, d.product_name
FROM analytics.fact_price  AS f
JOIN analytics.dim_date    AS dd USING (price_date)
JOIN analytics.dim_product AS d  USING (product_id)
JOIN analytics.dim_store   AS s  USING (store_id)
JOIN analytics.basket_v1   AS b  ON b.product_name = d.product_name
                                AND b.presentation = d.presentation
WHERE f.is_grocery
  AND unaccent(s.state) = 'Ciudad de Mexico';

CREATE TEMP VIEW missing AS
SELECT fn.fortnight, b.product_name, b.presentation
FROM (SELECT DISTINCT fortnight FROM cdmx_found) AS fn
CROSS JOIN analytics.basket_v1 AS b
WHERE NOT EXISTS (
    SELECT 1 FROM cdmx_found AS c
    WHERE c.fortnight = fn.fortnight AND c.product_name = b.product_name
);

\echo '1. Basket products missing in Mexico City, per fortnight'
SELECT fortnight, product_name, presentation FROM missing ORDER BY fortnight;

\echo '2. Presentations of the missing product that DO appear in Mexico City that fortnight'
SELECT m.fortnight, d.presentation, count(*) AS prices, bool_or(f.is_grocery) AS in_grocery_scope
FROM missing AS m
JOIN analytics.dim_product AS d  ON d.product_name = m.product_name
JOIN analytics.fact_price  AS f  USING (product_id)
JOIN analytics.dim_date    AS dd ON dd.price_date = f.price_date AND dd.fortnight = m.fortnight
JOIN analytics.dim_store   AS s  ON s.store_id = f.store_id
WHERE unaccent(s.state) = 'Ciudad de Mexico'
GROUP BY m.fortnight, d.presentation
ORDER BY m.fortnight, prices DESC
LIMIT 20;

\echo '3. The exact basket presentation that fortnight, anywhere in the country'
SELECT m.fortnight, unaccent(s.state) AS state, count(*) AS prices
FROM missing AS m
JOIN analytics.dim_product AS d  ON d.product_name = m.product_name
                                AND d.presentation = m.presentation
JOIN analytics.fact_price  AS f  USING (product_id)
JOIN analytics.dim_date    AS dd ON dd.price_date = f.price_date AND dd.fortnight = m.fortnight
JOIN analytics.dim_store   AS s  ON s.store_id = f.store_id
GROUP BY m.fortnight, unaccent(s.state)
ORDER BY m.fortnight, prices DESC
LIMIT 20;

\echo '4. The same presentation in the fortnights where it IS found (for comparison)'
SELECT dd.fortnight, count(*) AS prices_in_cdmx
FROM analytics.fact_price  AS f
JOIN analytics.dim_date    AS dd USING (price_date)
JOIN analytics.dim_product AS d  USING (product_id)
JOIN analytics.dim_store   AS s  USING (store_id)
WHERE (d.product_name, d.presentation) IN (SELECT product_name, presentation FROM missing)
  AND unaccent(s.state) = 'Ciudad de Mexico'
GROUP BY dd.fortnight
ORDER BY dd.fortnight;

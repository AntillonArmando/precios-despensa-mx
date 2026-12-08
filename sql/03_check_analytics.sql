-- Data quality checks for the analytics layer.
-- Every number here can be reconciled against the clean layer.

\echo '1. Dimension sizes (basket items must be 15)'
SELECT
    (SELECT count(*) FROM analytics.dim_store)   AS stores,
    (SELECT count(*) FROM analytics.dim_product) AS products,
    (SELECT count(*) FROM analytics.dim_date)    AS days,
    (SELECT count(DISTINCT basket_item) FROM analytics.basket_v1) AS basket_items,
    (SELECT count(*) FROM analytics.basket_v1)   AS basket_spellings;

\echo '2. Reconciliation: observations in fact_price must equal rows in clean'
SELECT
    (SELECT count(*) FROM clean.prices)                   AS clean_rows,
    (SELECT sum(observations) FROM analytics.fact_price)  AS fact_observations,
    (SELECT count(*) FROM analytics.fact_price)           AS fact_rows;

\echo '3. Conflicts resolved with the median (must match the clean checks)'
SELECT count(*) FILTER (WHERE has_conflict) AS conflicts_resolved
FROM analytics.fact_price;

\echo '4. Grocery scope'
SELECT
    count(*) FILTER (WHERE is_grocery)     AS grocery_prices,
    count(*) FILTER (WHERE NOT is_grocery) AS other_prices
FROM analytics.fact_price;

\echo '5. Prices per fortnight'
SELECT d.fortnight, count(*) AS prices, count(DISTINCT f.store_id) AS stores
FROM analytics.fact_price AS f
JOIN analytics.dim_date AS d USING (price_date)
GROUP BY d.fortnight
ORDER BY d.fortnight;

\echo '6. Basket products found per fortnight in Mexico City (must be 15 in every fortnight)'
SELECT dd.fortnight, count(DISTINCT d.product_name) AS basket_products_found
FROM analytics.fact_price  AS f
JOIN analytics.dim_date    AS dd USING (price_date)
JOIN analytics.dim_product AS d  USING (product_id)
JOIN analytics.dim_store   AS s  USING (store_id)
JOIN analytics.basket_v1   AS b  ON b.product_name = d.product_name
                                AND b.presentation = d.presentation
WHERE f.is_grocery
  AND unaccent(s.state) = 'Ciudad de Mexico'
GROUP BY dd.fortnight
ORDER BY dd.fortnight;

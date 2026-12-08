-- Data quality checks for the analytics layer.
-- Every number here can be reconciled against the clean layer.

\echo '1. Dimension sizes (expected: 1,779 stores, 15 days, 15 basket items)'
SELECT
    (SELECT count(*) FROM analytics.dim_store)   AS stores,
    (SELECT count(*) FROM analytics.dim_product) AS products,
    (SELECT count(*) FROM analytics.dim_date)    AS days,
    (SELECT count(*) FROM analytics.basket_v1)   AS basket_items;

\echo '2. Reconciliation: observations in fact_price = rows in clean (expected 656,063)'
SELECT
    (SELECT count(*) FROM clean.prices)                   AS clean_rows,
    (SELECT sum(observations) FROM analytics.fact_price)  AS fact_observations,
    (SELECT count(*) FROM analytics.fact_price)           AS fact_rows;

\echo '3. Conflicts resolved with the median (expected 896, same as clean checks)'
SELECT count(*) FILTER (WHERE has_conflict) AS conflicts_resolved
FROM analytics.fact_price;

\echo '4. Grocery scope'
SELECT
    count(*) FILTER (WHERE is_grocery)     AS grocery_prices,
    count(*) FILTER (WHERE NOT is_grocery) AS other_prices
FROM analytics.fact_price;

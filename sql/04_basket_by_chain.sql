-- Question: which chain has the cheapest v1 basket in Mexico City?
-- Built on the analytics star schema. Pinned to the fortnight shown in the README;
-- change the fortnight below to ask about another one.
-- Rules:
--   - Price of a product in a chain = median of its daily prices in that chain.
--   - Only chains that sell all 15 products are ranked.

CREATE TEMP VIEW chain_product AS
SELECT
    s.chain,
    d.product_name,
    (percentile_cont(0.5) WITHIN GROUP (ORDER BY f.price_mxn))::numeric(12, 2)
        AS median_price_mxn
FROM analytics.fact_price  AS f
JOIN analytics.dim_store   AS s USING (store_id)
JOIN analytics.dim_product AS d USING (product_id)
JOIN analytics.dim_date    AS dd USING (price_date)
JOIN analytics.basket_v1   AS b ON b.product_name = d.product_name
                               AND b.presentation = d.presentation
WHERE f.is_grocery
  AND dd.fortnight = '2026-07-Q1'
  AND unaccent(s.state) = 'Ciudad de Mexico'
GROUP BY s.chain, d.product_name;

\echo '1. Cheapest full basket by chain, Mexico City, 2026-07-Q1 (MXN)'
SELECT
    chain,
    count(*)               AS products_found,
    sum(median_price_mxn)  AS basket_total_mxn
FROM chain_product
GROUP BY chain
HAVING count(*) = (SELECT count(DISTINCT basket_item) FROM analytics.basket_v1)
ORDER BY basket_total_mxn;

\echo '2. Chains missing exactly one product: which one?'
SELECT c.chain, b.product_name AS missing_product
FROM (
    SELECT chain
    FROM chain_product
    GROUP BY chain
    HAVING count(*) = (SELECT count(DISTINCT basket_item) FROM analytics.basket_v1) - 1
) AS c
CROSS JOIN (SELECT DISTINCT product_name FROM analytics.basket_v1) AS b
WHERE NOT EXISTS (
    SELECT 1 FROM chain_product AS cp
    WHERE cp.chain = c.chain AND cp.product_name = b.product_name
)
ORDER BY c.chain;

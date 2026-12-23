-- Question: where should you buy groceries in Mexico City?
-- Reads only the serving schema, so it runs in milliseconds after the pipeline.
-- Backs the "Where to shop" conclusion in the README.

-- Average basket per chain, using only the fortnights in which every chain is
-- ranked. Prices move over the year, so averaging different fortnights per
-- chain would mix the chain's prices with the calendar.
\echo '1. Chains compared over the same fortnights (MXN)'
WITH shared AS (
    SELECT fortnight
    FROM serving.chain_basket
    GROUP BY fortnight
    HAVING count(*) = (SELECT count(DISTINCT chain) FROM serving.chain_basket)
),
averages AS (
    SELECT chain, count(*) AS fortnights, avg(basket_total_mxn) AS avg_basket
    FROM serving.chain_basket
    JOIN shared USING (fortnight)
    GROUP BY chain
)
SELECT
    chain,
    fortnights,
    round(avg_basket, 2)                             AS avg_basket_mxn,
    round(avg_basket - min(avg_basket) OVER (), 2)   AS extra_vs_cheapest_mxn
FROM averages
ORDER BY avg_basket;

\echo '2. Head to head: in how many shared fortnights the first chain was cheaper'
SELECT
    a.chain,
    b.chain                                                        AS compared_with,
    count(*) FILTER (WHERE a.basket_total_mxn < b.basket_total_mxn) AS times_cheaper,
    count(*)                                                       AS fortnights
FROM serving.chain_basket AS a
JOIN serving.chain_basket AS b USING (fortnight)
WHERE a.chain = 'Chedraui Selecto' AND b.chain <> a.chain
GROUP BY a.chain, b.chain
ORDER BY times_cheaper;

-- Other store types do not sell all 15 products, so they are compared with
-- supermarkets product by product, fortnight by fortnight.
\echo '3. Other store types against supermarkets, per product'
SELECT
    o.store_type,
    o.basket_item,
    count(*)                                                            AS fortnights,
    count(*) FILTER (WHERE o.median_price_mxn < s.median_price_mxn)     AS times_cheaper,
    round(100 * (percentile_cont(0.5) WITHIN GROUP (
        ORDER BY o.median_price_mxn / s.median_price_mxn) - 1)::numeric, 0) AS median_diff_pct,
    min(o.stores) || '-' || max(o.stores)                               AS stores_sampled
FROM serving.store_type_item_prices AS o
JOIN serving.store_type_item_prices AS s USING (fortnight, basket_item)
WHERE s.store_type LIKE 'Supermercado%'
  AND o.store_type <> s.store_type
GROUP BY o.store_type, o.basket_item
ORDER BY o.store_type, median_diff_pct;

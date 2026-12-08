-- Question: how did the price of the v1 basket change during 2026 in Mexico City?
-- Rules:
--   - Price of an item in a fortnight = median of all its daily store prices
--     in Mexico City (every chain, market and shop in grocery scope).
--   - Basket total = sum of the 15 item prices.
--   - Changes are measured against the first fortnight available (2026-01-Q1).
-- Note: Profeco did not publish 2026-02-Q1, March or April.

CREATE TEMP VIEW basket_prices AS
SELECT dd.fortnight, b.basket_item, s.chain, f.price_mxn
FROM analytics.fact_price  AS f
JOIN analytics.dim_date    AS dd USING (price_date)
JOIN analytics.dim_product AS d  USING (product_id)
JOIN analytics.dim_store   AS s  USING (store_id)
JOIN analytics.basket_v1   AS b  ON b.product_name = d.product_name
                                AND b.presentation = d.presentation
WHERE f.is_grocery
  AND unaccent(s.state) = 'Ciudad de Mexico';

CREATE TEMP VIEW item_fortnight AS
SELECT
    fortnight,
    basket_item,
    (percentile_cont(0.5) WITHIN GROUP (ORDER BY price_mxn))::numeric(12, 2) AS median_price_mxn,
    count(*) AS prices
FROM basket_prices
GROUP BY fortnight, basket_item;

\echo '1. Basket total per fortnight, Mexico City (MXN)'
WITH totals AS (
    SELECT fortnight, count(*) AS items, sum(median_price_mxn) AS basket_total_mxn
    FROM item_fortnight
    GROUP BY fortnight
)
SELECT
    fortnight,
    items,
    basket_total_mxn,
    basket_total_mxn - first_value(basket_total_mxn) OVER w AS change_vs_first_mxn,
    round(100 * (basket_total_mxn / first_value(basket_total_mxn) OVER w - 1), 1)
        AS change_vs_first_pct
FROM totals
WINDOW w AS (ORDER BY fortnight)
ORDER BY fortnight;

\echo '2. Each item: first vs last fortnight, and its range over the year (MXN)'
WITH bounds AS (
    SELECT min(fortnight) AS first_f, max(fortnight) AS last_f FROM item_fortnight
),
per_item AS (
    SELECT
        i.basket_item,
        max(i.median_price_mxn) FILTER (WHERE i.fortnight = b.first_f) AS first_mxn,
        max(i.median_price_mxn) FILTER (WHERE i.fortnight = b.last_f)  AS last_mxn,
        min(i.median_price_mxn)                                        AS year_min_mxn,
        max(i.median_price_mxn)                                        AS year_max_mxn
    FROM item_fortnight AS i
    CROSS JOIN bounds AS b
    GROUP BY i.basket_item
)
SELECT
    basket_item,
    first_mxn,
    last_mxn,
    last_mxn - first_mxn                                AS change_mxn,
    round(100 * (last_mxn / first_mxn - 1), 1)          AS change_pct,
    year_min_mxn,
    year_max_mxn,
    round(100 * (year_max_mxn / year_min_mxn - 1), 1)   AS swing_pct
FROM per_item
ORDER BY abs(last_mxn - first_mxn) DESC;

\echo '3. Item price per fortnight (MXN), for the chart'
SELECT basket_item, fortnight, median_price_mxn, prices
FROM item_fortnight
ORDER BY basket_item, fortnight;

-- Chains: only chains that sell all 15 items in a fortnight are ranked in it.
CREATE TEMP VIEW chain_ranked AS
WITH chain_item AS (
    SELECT fortnight, chain, basket_item,
           percentile_cont(0.5) WITHIN GROUP (ORDER BY price_mxn) AS median_price
    FROM basket_prices
    GROUP BY fortnight, chain, basket_item
),
chain_total AS (
    SELECT fortnight, chain, round(sum(median_price)::numeric, 2) AS basket_total_mxn
    FROM chain_item
    GROUP BY fortnight, chain
    HAVING count(*) = (SELECT count(DISTINCT basket_item) FROM analytics.basket_v1)
)
SELECT
    fortnight,
    chain,
    basket_total_mxn,
    rank()   OVER (PARTITION BY fortnight ORDER BY basket_total_mxn) AS rank_in_fortnight,
    count(*) OVER (PARTITION BY fortnight)                           AS chains_ranked
FROM chain_total;

\echo '4. Cheapest full basket per fortnight'
SELECT fortnight, chain, basket_total_mxn, chains_ranked
FROM chain_ranked
WHERE rank_in_fortnight = 1
ORDER BY fortnight;

\echo '5. How often each chain was the cheapest, and its average rank'
SELECT
    chain,
    count(*)                                         AS fortnights_ranked,
    count(*) FILTER (WHERE rank_in_fortnight = 1)    AS times_cheapest,
    round(avg(rank_in_fortnight), 1)                 AS avg_rank
FROM chain_ranked
GROUP BY chain
ORDER BY times_cheapest DESC, avg_rank;

\echo '6. Every ranked chain per fortnight (MXN), for the chart'
SELECT chain, fortnight, basket_total_mxn, rank_in_fortnight
FROM chain_ranked
ORDER BY chain, fortnight;

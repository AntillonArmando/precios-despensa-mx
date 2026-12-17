-- Serving layer: small, pre-aggregated tables that dashboards read as they are.
--
--   analytics (star schema, millions of rows)  ->  serving (a few hundred rows)
--
-- Scope of every table: Mexico City, grocery scope (fact_price.is_grocery),
-- the 15 products of basket_v1. Same rules as sql/05_basket_over_time.sql:
--   - price of an item in a fortnight = median of its daily store prices
--   - basket total = sum of the 15 item medians
--   - a chain or store type is ranked only if it sells all 15 items that fortnight
--
-- scripts/export_serving.py writes every table of this schema to serving/*.csv.
-- Nothing here depends on when it runs (no now()), so rebuilding with the same
-- data produces byte-identical files.
-- Rebuilt from scratch on every run. ASCII only.

BEGIN;

DROP SCHEMA IF EXISTS serving CASCADE;
CREATE SCHEMA serving;

-- Every in-scope Mexico City price of a basket item (helper, not exported).
CREATE TEMP TABLE cdmx_basket_prices AS
SELECT
    dd.fortnight,
    b.basket_item,
    s.chain,
    s.store_type,
    f.store_id,
    f.price_mxn
FROM analytics.fact_price  AS f
JOIN analytics.dim_date    AS dd USING (price_date)
JOIN analytics.dim_product AS d  USING (product_id)
JOIN analytics.dim_store   AS s  USING (store_id)
JOIN analytics.basket_v1   AS b  ON b.product_name = d.product_name
                                AND b.presentation = d.presentation
WHERE f.is_grocery
  AND unaccent(s.state) = 'Ciudad de Mexico';

-- ---------------------------------------------------------------------------
-- fortnights: every fortnight in the date range, including the ones Profeco
-- did not publish (has_data = 0), so charts can show the gaps honestly.
-- ---------------------------------------------------------------------------
CREATE TABLE serving.fortnights AS
SELECT
    dd.fortnight,
    min(dd.price_date)                                          AS period_start,
    max(dd.price_date)                                          AS period_end,
    row_number() OVER (ORDER BY dd.fortnight)::int              AS fortnight_order,
    -- Exported as 1/0: CSV has no boolean type, and every tool reads 1/0.
    EXISTS (SELECT 1 FROM cdmx_basket_prices AS p
            WHERE p.fortnight = dd.fortnight)::int              AS has_data
FROM analytics.dim_date AS dd
GROUP BY dd.fortnight;

-- ---------------------------------------------------------------------------
-- basket_item_prices: each item's median price per fortnight.
-- ---------------------------------------------------------------------------
CREATE TABLE serving.basket_item_prices AS
SELECT
    fortnight,
    basket_item,
    (percentile_cont(0.5) WITHIN GROUP (ORDER BY price_mxn))::numeric(12, 2) AS median_price_mxn,
    count(*)::int                                                            AS prices,
    count(DISTINCT store_id)::int                                            AS stores
FROM cdmx_basket_prices
GROUP BY fortnight, basket_item;

-- ---------------------------------------------------------------------------
-- basket_total: the basket per fortnight, and its change vs the first one.
-- ---------------------------------------------------------------------------
CREATE TABLE serving.basket_total AS
WITH totals AS (
    SELECT fortnight, count(*)::int AS items, sum(median_price_mxn) AS basket_total_mxn
    FROM serving.basket_item_prices
    GROUP BY fortnight
)
SELECT
    fortnight,
    items,
    basket_total_mxn,
    basket_total_mxn - first_value(basket_total_mxn) OVER w                      AS change_vs_first_mxn,
    round(100 * (basket_total_mxn / first_value(basket_total_mxn) OVER w - 1), 1) AS change_vs_first_pct
FROM totals
WINDOW w AS (ORDER BY fortnight);

-- ---------------------------------------------------------------------------
-- chain_basket: full basket per chain and fortnight, ranked (1 = cheapest).
-- ---------------------------------------------------------------------------
CREATE TABLE serving.chain_basket AS
WITH chain_item AS (
    SELECT fortnight, chain, basket_item,
           percentile_cont(0.5) WITHIN GROUP (ORDER BY price_mxn) AS median_price
    FROM cdmx_basket_prices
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
    rank()   OVER (PARTITION BY fortnight ORDER BY basket_total_mxn)::int AS rank_in_fortnight,
    count(*) OVER (PARTITION BY fortnight)::int                           AS chains_ranked
FROM chain_total;

-- ---------------------------------------------------------------------------
-- chain_summary: how often each chain was the cheapest, and its average rank.
-- ---------------------------------------------------------------------------
CREATE TABLE serving.chain_summary AS
SELECT
    chain,
    count(*)::int                                       AS fortnights_ranked,
    count(*) FILTER (WHERE rank_in_fortnight = 1)::int  AS times_cheapest,
    round(avg(rank_in_fortnight), 1)                    AS avg_rank,
    round(avg(basket_total_mxn), 2)                     AS avg_basket_mxn
FROM serving.chain_basket
GROUP BY chain;

-- ---------------------------------------------------------------------------
-- store_type_item_prices: each item's median price per store type
-- (supermarket, market, ...) and fortnight. Item level, because a store type
-- that does not carry every item can still be compared item by item.
-- ---------------------------------------------------------------------------
CREATE TABLE serving.store_type_item_prices AS
SELECT
    fortnight,
    store_type,
    basket_item,
    (percentile_cont(0.5) WITHIN GROUP (ORDER BY price_mxn))::numeric(12, 2) AS median_price_mxn,
    count(*)::int                                                            AS prices,
    count(DISTINCT store_id)::int                                            AS stores
FROM cdmx_basket_prices
GROUP BY fortnight, store_type, basket_item;

-- ---------------------------------------------------------------------------
-- store_type_basket: full basket per store type and fortnight.
-- ---------------------------------------------------------------------------
CREATE TABLE serving.store_type_basket AS
SELECT
    fortnight,
    store_type,
    sum(median_price_mxn) AS basket_total_mxn,
    sum(stores)::int      AS store_item_pairs
FROM serving.store_type_item_prices
GROUP BY fortnight, store_type
HAVING count(*) = (SELECT count(DISTINCT basket_item) FROM analytics.basket_v1);

-- ---------------------------------------------------------------------------
-- dataset_info: one row describing the data behind the files.
-- ---------------------------------------------------------------------------
CREATE TABLE serving.dataset_info AS
SELECT
    (SELECT min(fortnight) FROM serving.basket_total)       AS first_fortnight,
    (SELECT max(fortnight) FROM serving.basket_total)       AS last_fortnight,
    (SELECT count(*) FROM serving.basket_total)::int        AS fortnights_published,
    (SELECT count(*) FROM cdmx_basket_prices)::int          AS prices_in_scope,
    (SELECT count(DISTINCT store_id) FROM cdmx_basket_prices)::int AS stores_in_scope,
    'Profeco, Quien es Quien en los Precios (datos.gob.mx)'::text  AS source;

COMMIT;

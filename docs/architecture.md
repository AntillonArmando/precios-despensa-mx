# Architecture

Design of the pipeline, the decisions behind it and the evidence that supports each one.

## Layers

```
 Profeco CSV  →   RAW            →   CLEAN              →   ANALYTICS
                  as received        typed, normalized,     star schema,
                                     deduplicated           ready for questions
```

### `raw`: as received

- Every row of every file, unchanged: **whole country, all catalogs**.
- **All columns stored as text**, so a malformed value never breaks the load. Problems are detected in the next layer.
- Two control columns on every row: `source_file` and `loaded_at`. Any value can be traced back to the file it came from.
- **Grain:** one row of a source CSV.

### `clean`: typed, normalized, deduplicated

- Correct types: price as numeric, date as date.
- Normalized text: lowercase comparisons, no accents, no extra spaces.
- Cross-catalog duplicates removed (see [Deduplication](#deduplication-across-catalogs)); price conflicts kept (see [Price conflicts](#price-conflicts)).
- Store identity built here (see [Store key](#store-key)).
- **Grain:** one price, of one product, in one store, on one date. No duplicates.

### `analytics`: star schema

```
                 dim_product
                      │
  dim_date ─── fact_price ─── dim_store
                      │
                 basket_v1
```

| Table | Grain | Contents |
| --- | --- | --- |
| `fact_price` | One price per product, per store, per day | `price_mxn` (median of observed prices), `observations`, `has_conflict`, `is_pacic`, `is_grocery` |
| `dim_product` | One product (name + presentation + brand + category) | `product_id` (hash), name, presentation, brand, category |
| `dim_store` | One store | `store_id`, chain, store name, store type, address, municipality, state, coordinates |
| `dim_date` | One day | Date, year, month, fortnight (`2026-07-Q1`), day of week |
| `basket_v1` | One basket item | The 15 products of the v1 basket (any brand) |

- **Primary key = grain.** `fact_price` is keyed on `(store_id, product_id, price_date)`, so the database enforces one price per product, store and day.
- **Foreign keys** from `fact_price` to every dimension: no price can point to a store, product or date that does not exist.
- **Conflicts are resolved here** with the median and flagged with `has_conflict` (see [Price conflicts](#price-conflicts)).
- **`is_grocery`** is true when any of the price's catalogs is in scope (decision 1). The scope lives in one place.

A star schema stores each store's details once instead of repeating them on thousands of price rows, and keeps analytical queries simple. Changing the basket only changes `basket_v1`.

### Validation (first fortnight of July 2026)

SQL: [`sql/03_check_analytics.sql`](../sql/03_check_analytics.sql)

| Check | Result |
| --- | --- |
| Stores / products / days / basket items | 1,779 / 3,704 / 15 / 15 |
| Observations in `fact_price` = rows in `clean` | 656,063 = 656,063 |
| Rows in `fact_price` | 655,114 (conflicts collapsed into one row each) |
| Conflicts resolved with the median | 896 |
| Grocery / other prices | 400,738 / 254,376 |

## Store key

The source data has **no store ID**.

**Natural key:** `chain + store name + address + municipality + state`, each normalized before joining.

**Surrogate key:** `store_id` = first 12 characters of the MD5 hash of the natural key. The same store gets the same ID in every fortnight, and other tables reference a short ID instead of five text columns.

**Coordinates are not part of the key.** See the evidence below.

### Validation (first fortnight of July 2026)

Script: [`scripts/validate_store_key.py`](../scripts/validate_store_key.py)

| Check | Result |
| --- | --- |
| Stores identified | 1,779 |
| Hash collisions | 0 |
| Stores merged by text normalization | 0 (text is consistent within one file) |
| **Risk A:** one key, coordinates > ~100 m apart (two stores merged) | **0** |
| **Risk B:** same chain and coordinates, different keys (one store split) | 25 locations, **0 real splits** |

The 25 Risk B cases, by chain:

| Chain | Cases | Explanation |
| --- | --- | --- |
| Central de Abasto | 14 | Different stalls inside the same wholesale market |
| Tortillerías Tradicionales | 7 | Different tortilla shops, mostly inside the same market |
| Mercado Público | 2 | Different stalls inside the same market |
| Mega Soriana | 1 | Two different branches **with the same coordinates** |
| Pescados y Mariscos Miguel Hidalgo | 1 | Two fish shops inside the same market |

### Finding: coordinates are sometimes wrong

Coordinates are not only imprecise in markets (where every stall gets the market's location). **Some are assigned to the wrong store:**

- **Mega Soriana La Viga** (Iztapalapa) has the same coordinates as **Mega Soriana Tacuba** (Miguel Hidalgo), about 12 km away. The point is in Tacuba.
- **Tortillería Lupita** (Iztapalapa, Mexico City) has the same coordinates as **Tortillería Xitle** (Ecatepec, State of Mexico). The point is in Ecatepec.

**Consequences:**

1. Coordinates are a store attribute, never part of its identity.
2. A data quality rule will flag coordinates that are inconsistent with the declared municipality.
3. Flagged stores are excluded from any map.

### Pending

- **Splits across fortnights:** a store whose address is written differently in another file would get a new ID. To be checked when more files are loaded.
- **Generic names:** stores like `tortilleria sin nombre` rely entirely on the address to be told apart.

## Deduplication across catalogs

**Problem:** 9,846 rows are identical except for `catalogo`. The same price appears in more than one catalog.

**Decision:** keep **one row per price**, with a `catalogs` array listing every catalog it appeared in, and an `is_pacic` flag.

| Option | Problem |
| --- | --- |
| Keep both rows | Double-counts prices in every average |
| Drop the duplicate | Loses the fact that the product is part of PACIC |
| One row, keep only one catalog | A price in an in-scope and an out-of-scope catalog could be filtered out by mistake |
| **One row + `catalogs` array + `is_pacic` flag** | Nothing lost, nothing double-counted |

### Evidence (first fortnight of July 2026)

SQL: [`sql/02_investigate_clean.sql`](../sql/02_investigate_clean.sql)

| Catalogs merged | Rows |
| --- | --- |
| Básicos + PACIC | 5,562 |
| Frutas y Legumbres + PACIC | 4,076 |
| Electrodomésticos + Útiles Escolares | 174 |
| Frutas y Legumbres + Mercados | 32 |
| Mercados + Pescados y Mariscos | 2 |
| **Total** | **9,846** |

- 208 merges do not involve PACIC. None of them mixes an in-scope and an out-of-scope catalog in this file, but nothing guarantees that for other files, hence the `catalogs` array.
- **15,101 prices exist only in PACIC.** Dropping the PACIC catalog would have lost them.

## Price conflicts

**Problem:** 896 cases where the **same product, store and date has more than one price** (0.14% of clean rows). They are not duplicates: both prices were observed.

### Hypothesis rejected

The initial hypothesis was that PACIC, a government price agreement, would be the cheaper price in a PACIC vs regular conflict. **The data says otherwise:**

| PACIC vs other catalog conflicts | 265 |
| --- | --- |
| PACIC cheaper | 138 |
| PACIC more expensive | 127 |
| Average difference | PACIC 2.3% **more expensive** |

Most conflicts do not involve PACIC at all. They happen **within the same catalog**:

| Catalogs involved | Conflicts |
| --- | --- |
| Básicos | 271 |
| Útiles Escolares | 172 |
| Básicos vs PACIC | 151 |
| Frutas y Legumbres vs PACIC | 114 |
| Medicamentos | 73 |
| Mercados | 61 |
| Others | 54 |

Example: the same canola oil, same brand, same store, same day, at $43.50 and $49.90. The data cannot tell why (two captures on the same day, a regular and a promotional price, or two products with the same description), so neither price can be called correct.

### Decision

- **`clean` keeps every observed price.** No price is dropped without a reason.
- **`analytics` resolves conflicts:** the price of a product in a store on a date is the **median** of its observed prices, with a `has_conflict` flag.
- **The conflict rate is a data quality metric.** 0.14% is the baseline; a jump in another file signals a change in the source.

## Idempotent loads

Loading the same fortnight twice must leave exactly the same result as loading it once.

1. **Load control table:** which files were loaded, when, and how many rows each had.
2. **Reloading a file:** delete that file's rows from `raw` (using `source_file`), then insert again.
3. **Both steps in one transaction:** a failed load never leaves a half-deleted file.
4. **Safety net:** a unique constraint on the natural key of a price in `clean`. Duplicates are rejected by the database instead of stored silently.

## Data quality rules (so far)

| Rule | Layer | Origin |
| --- | --- | --- |
| Completeness of key columns ≥ 95% per file | raw | Standard practice |
| No price ≤ 0 | clean | Exploration |
| Conflict rate (same product, store and date, different prices) stays near 0.14% | clean | Price conflicts |
| Rows in several catalogs = merged duplicates | clean | Deduplication |
| Coordinates inconsistent with the declared municipality | clean | Store key validation |
| Store present in one fortnight and missing in the next | clean | Pending (splits across fortnights) |

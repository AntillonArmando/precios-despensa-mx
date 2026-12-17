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

### `clean`: decoded, repaired, typed, normalized, deduplicated

- Broken text fixed first: CP850 files decoded and `?` characters repaired (see [Source text damage](#source-text-damage)).
- Correct types: price as numeric, date as date.
- Normalized text: lowercase comparisons, no accents, no extra spaces. Catalog names stored lowercase without accents (`basicos`, `pacic`).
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

## Source text damage

Found when the full 2026 history was loaded (9 fortnights, 5,349,685 rows). **Profeco does not write text consistently between files.** Left alone, it silently split stores and products: the same store got a different `store_id` in different months, and the basket could not find its products.

### What was wrong

| Problem | Files | Example | Effect |
| --- | --- | --- | --- |
| Catalog names written differently | Jan–Jun vs Jul | `Basicos`, `Pacic` vs `Básicos`, `PACIC` | PACIC prices from Jan–Jun not flagged and partly left out of the grocery scope |
| **Whole file in a broken encoding** | Jan Q1, Jan Q2, Feb Q2 | `Benito Juµrez`, `Azécar`, `Chöcharo` | Every accented store, product and municipality differed from other months |
| **Accented letters replaced by `?`** | Mostly Jun (≈350k rows per file), some May | `Coyoac?n`, `Acido F?lico`, `Delegaci?n` | Same as above, and not decodable by a fixed rule |
| Same presentation with different capitals | May | `Roatán/Portalimón` vs `roatán/portalimón` | Banana missing from the May basket |
| Rows identical in every column | May, Jun | 132 rows | Collapsed by deduplication |
| Three extra columns | Jun | `folio`, `cv_producto`, `cv_marca` | Stored in `raw`; not used (`cv_producto` maps to several presentations, so it is not a product ID) |

### Fix 1: decode the broken files (step 0a)

The January and February text was uppercase CP850, read as Latin-1 and then title-cased. That damage follows a **fixed rule**, so it is decoded, not guessed: `µ`→á, `à`→ó, `ö`→í, `é`→ú, `¥`→ñ, and so on (`clean.fix_cp850()`).

- **Validated before applying it:** 84%–96% of the decoded values appear verbatim in the May and July files (the rest are products no longer sold later), and none of those files contains a genuine `é`.
- Applied **only to files that contain the marker characters**, detected by the SQL itself. A clean file, where `é` really is `é`, is never touched.

### Fix 2: repair `?` against a reference dictionary (step 0b)

A `?` cannot be decoded: `Ma?z` could be any letter. But other files contain the same values written correctly. For every damaged value, the build looks for values in the same column, without `?` and with accents, that match it with each `?` standing for exactly one character.

- **Exactly one candidate → repaired.** Zero or several → left as is and counted.
- Every repair comes from a value seen in the data; nothing is invented. The log is kept in `clean.text_repairs`.
- Fix 1 must run first: before it, `Benito Ju?rez` matched both `Benito Juárez` and the broken `Benito Juµrez`, so almost everything was ambiguous.

### Fix 3: match the basket without case or accents

`basket_v1` maps each of the 15 items to every spelling found in the data (`basket_item` → `product_name`, `presentation`).

### Result

| Check | Before | After |
| --- | --- | --- |
| Distinct stores | 4,481 | **2,296** (about half were the same store split by spelling) |
| Damaged `?` values repaired | few (most ambiguous) | **1,639 repaired**, 70 ambiguous, 20 without a match |
| PACIC rows | 50,841 | **219,630** |
| Basket products found in Mexico City | 11 of 15 in Jan, Feb, Jun; 14 in May | **15 of 15 in all 9 fortnights** |
| July Q1 clean rows (regression) | 656,063 | 656,063 |
| First result in README (regression) | $462.70 … | identical |

Every row in `clean` carries `encoding_fixed` and `text_repaired`, so any number can be traced back to whether its text was touched.

## Idempotent loads

Loading the same fortnight twice must leave exactly the same result as loading it once.

1. **Load control table:** which files were loaded, when, and how many rows each had.
2. **Reloading a file:** delete that file's rows from `raw` (using `source_file`), then insert again.
3. **Both steps in one transaction:** a failed load never leaves a half-deleted file.
4. **Safety net:** a unique constraint on the natural key of a price in `clean`. Duplicates are rejected by the database instead of stored silently.
5. **Incremental:** the loader stores a SHA-256 of every file in `raw.load_log` and skips files whose content has not changed. A new fortnight loads only its own file; `--force` reloads everything.

## Performance

The clean build took 10-13 minutes on a laptop (Docker Desktop on WSL2, about 3.5 GB of RAM shared by every container). It was cut to **under 4 minutes** without changing a single output row.

### Method

1. **Measure before changing anything.** `scripts/profile_clean.py` runs `sql/02_create_clean.sql` statement by statement, times each one, and runs the two heavy statements under `EXPLAIN (ANALYZE, BUFFERS)` to get the time of every node in the plan. Everything runs in one transaction that is rolled back, so profiling never changes the database.
2. **One change at a time**, profiled again after each one.
3. **Regression test after each change:** a copy of `clean.prices` built by the old code is compared with the new one using `EXCEPT ALL` in both directions. Both counts must be 0, and every quality gate must report the same values.
4. **Compare like with like.** Single pipeline runs on the same code varied between 590 and 770 s (cold vs warm cache, other load on the laptop), more than some of the improvements. Decisions were made on profiler runs, then confirmed with a full pipeline run.

### What the profile showed

| Step | Time | Share |
| --- | ---: | ---: |
| Per-row text normalization for the store key (`unaccent`, `regexp_replace`, `md5`) | ~240 s | 31% |
| Copying every raw row into a decoded temp table (~3.5 GB) | 139 s | 18% |
| Sorting 5.3M wide rows for deduplication, on disk (`work_mem` = 4 MB) | 129 s | 17% |
| `text_repairs`: reading 5.3M rows to find ~13 thousand distinct values | 60 s | 8% |
| The 8 joins against the repair dictionary | ~21 s | 3% |

The first guess was the 8 joins. The profile proved it wrong: each lookup table has 1-598 rows, so the hash tables fit in memory and the joins were almost free.

### The fix: work per distinct value, not per row

5.3M rows contain only ~13 thousand distinct texts in the columns being cleaned, and 5,043 distinct stores. The build was repeating the same work millions of times.

1. **Store keys and catalogs computed once per distinct value** (`store_keys`, `catalog_map`), then joined.
2. **The decoded copy of every row replaced by a value dictionary.** `value_map` holds each distinct raw text once with its CP850 decoding; `final_map` adds the repair. `clean.prices` now reads `raw.prices` directly and looks up the final text. The dictionary key includes whether the file is CP850, because the same raw text must be decoded in a broken file and kept in a clean one.

### Result (profiler runs, same machine)

| Step | Before | Change 1 | Change 2 |
| --- | ---: | ---: | ---: |
| Per-row copy / value dictionary | 139 s | 152 s | 40 s |
| `text_repairs` | 60 s | 65 s | 0.1 s |
| Lookup tables | - | 25 s | 5 s |
| `CREATE TABLE clean.prices` | 489 s | 239 s | 145 s |
| Unique index | 48 s | 52 s | 25 s |
| **Total clean build** | **772 s** | **580 s** | **238 s (-69%)** |

Confirmed with a full pipeline run: clean in 234 s, whole pipeline in 5.8 minutes (from 12-15). Both regression comparisons returned 0 differing rows.

### Not done, on purpose

The deduplication sort still writes ~1.9 GB to disk (~100 s). Fitting it in memory would need about 2 GB of `work_mem`, more than half of the ~3.5 GB that every container shares; a smaller increase saves less and risks an out-of-memory crash in the middle of a build. The target was met, so the next hour is better spent on orchestration.

## Data quality rules

| Rule | Layer | Origin |
| --- | --- | --- |
| Completeness of key columns ≥ 95% per file | raw | Standard practice |
| No price ≤ 0 | clean | Exploration |
| Conflict rate (same product, store and date, different prices) stays near 0.14% | clean | Price conflicts |
| Rows in several catalogs + exact duplicates = merged duplicates | clean | Deduplication |
| Damaged `?` values: repaired / ambiguous / no match, per column | clean | Source text damage |
| Basket has all 15 products in every fortnight | analytics | Source text damage |
| Header = 15 required columns + only known optional ones | raw (loader) | June extra columns |
| Coordinates inconsistent with the declared municipality | clean | Store key validation |
| Store present in one fortnight and missing in the next | clean | Pending (splits across fortnights) |

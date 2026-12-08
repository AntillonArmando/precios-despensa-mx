# How much does a grocery basket really cost in Mexico?

A data pipeline that turns Profeco's public retail price data into answers anyone can use: **where is my grocery list cheapest, and how much have prices really gone up?**

> **Status:** 🚧 In progress. The pipeline runs end to end on all 9 fortnights Profeco has published for 2026 (5.3M prices). Next: how the basket price changed over the year. See the [roadmap](#roadmap).

## The problem

Every two weeks, Mexico's consumer protection agency (Profeco) publishes hundreds of thousands of retail prices through its *Quién es Quién en los Precios* program. The data is public, but it is hard to use:

- One file per fortnight, **~666,000 rows and ~590 MB in memory**, published months after the prices were collected.
- **No product or store IDs.** Products and stores must be identified by combining several free-text columns.
- **Free-text product sizes** (`"Bolsa 20+2 Piezas. 561 Gr."`, `"Paquete C/18 Blanco"`), so prices cannot be compared directly.
- **The same price appears in more than one catalog**, which double-counts it in averages.

This project builds a pipeline that ingests, cleans and models that data so the questions above can be answered reliably.

## Questions it will answer

1. Which store chain has the cheapest basket in Mexico City?
2. How do supermarkets compare with traditional markets (*mercados*)?
3. How has the price of each product changed across 2026?
4. Did my basket go up more or less than official inflation?

## First result

**Which chain has the cheapest v1 basket in Mexico City?** First fortnight of July 2026, 15 products, median price per product in each chain. Only chains that sell all 15 products are ranked.

| Chain | Basket total (MXN) |
| --- | --- |
| Hipermercado Soriana | 462.70 |
| Mega Soriana | 463.30 |
| Chedraui | 464.40 |
| Wal-mart | 466.25 |
| Chedraui Selecto | 467.15 |
| Soriana Super | 468.75 |

- The gap between the cheapest and the most expensive full basket is **$6.05 MXN (1.3%)**: among large chains, prices are almost identical.
- Bodega Aurrera, La Comer, Sumesa and Walmart Express sell 14 of 15 products in the exact v1 presentation (missing tuna, sugar or oil), so they are not ranked. They likely sell those products in other sizes, which v2 will handle.
- One fortnight only. The full 2026 history will show whether this holds over time.

Query: [`sql/04_basket_by_chain.sql`](sql/04_basket_by_chain.sql)

## Scope (v1)

| Decision | Choice |
| --- | --- |
| Data | Profeco *Quién es Quién en los Precios*, open data from datos.gob.mx |
| Period | All 2026 fortnights |
| Geography | Whole country stored; analysis focused on Mexico City |
| Catalogs | Basic goods, fruits and vegetables, markets, fish and seafood, PACIC |
| Basket | 15 everyday products with a fixed size (eggs, milk, tortillas, beans, rice, oil, sugar, pasta, sliced bread, tuna, chicken, tomato, onion, potato, banana) |

v2 will normalize product sizes to compare prices per kilo or liter.

## Key findings so far

**The source text is not consistent between files, and it silently breaks comparisons over time.** January and February arrived in a broken encoding (`Benito Juµrez`, `Azécar`), June replaced accented letters with `?` in ~350,000 rows per file (`Coyoac?n`), and catalog names changed spelling mid-year. Left alone, about **half of the 4,481 "stores" were the same store split by spelling**, and the basket could not find sugar, tuna or tortillas in some months. The pipeline decodes the broken files with a fixed, validated rule and repairs `?` only when exactly one correct value exists elsewhere in the data. Result: **2,296 stores**, and the full basket in all 9 fortnights. Details: [`docs/architecture.md`](docs/architecture.md#source-text-damage).

From exploring the data (full notes in [`docs/exploration_notes.md`](docs/exploration_notes.md)):

- **Text search is unreliable:** searching "pan" (bread) returns panty liners and panela cheese; "papa" (potato) returns papaya.
- **The same product is split by spelling:** `Spaghetti No. 5` and `Spaghetti` are likely the same item, which skews any "most common" metric.
- **~1.6% of rows are the same price repeated in two catalogs** (85,682 across the year).
- **0.13% of prices conflict:** same product, store and day with two prices. Stable across all fortnights, so it is tracked as a quality metric.
- **31% of rows have no brand** (`S/M`): technically filled, effectively null.
- **Store coordinates are sometimes wrong:** two Mega Soriana branches 12 km apart share the same coordinates.
- **The mean price ($556 MXN) is misleading**, inflated by TVs and appliances; the median is $59.90.

## Roadmap

- [x] Explore the source data and document its problems
- [x] Define scope and the v1 basket
- [x] Design the architecture (layers, keys, deduplication) → [`docs/architecture.md`](docs/architecture.md)
- [x] Validate the store key against the data
- [x] Load raw data into PostgreSQL running in Docker
- [x] Build the clean layer (types, store key, deduplication)
- [x] Build the analytics layer (star schema)
- [x] First answer: cheapest basket by chain in Mexico City
- [x] Load the full 2026 history (9 fortnights) and fix source text damage
- [ ] Basket price over time
- [ ] Incremental loads per fortnight
- [x] Data quality checks (SQL, run after every build)
- [ ] Orchestration
- [ ] Public dashboard
- [ ] v2: normalize product sizes (price per kg/L)

## Architecture

```
datos.gob.mx  →  raw  →  clean  →  analytics  →  dashboard
 (CSV files)     (as-is)  (typed,     (star
                          deduped)    schema)
```

Details and the evidence behind each decision: [`docs/architecture.md`](docs/architecture.md).

Tools: Python (pandas, psycopg), PostgreSQL 17, Docker Compose. More will be added only when there is a concrete reason to.

## Repository structure

```
├── data/raw/                     # source CSVs (not versioned, see below)
├── docs/
│   ├── exploration_notes.md      # data profiling findings and scope decisions
│   └── architecture.md           # layers, keys, deduplication, conflicts, checks
├── scripts/
│   ├── load_raw.py               # idempotent loader: CSV → raw.prices
│   ├── explore_data.py           # data profiling: nulls, duplicates, dates, prices
│   ├── select_basket.py          # picks the v1 basket from the data
│   └── validate_store_key.py     # tests the store key against merge/split risks
├── sql/
│   ├── 01_create_raw.sql         # raw layer tables
│   ├── 02_create_clean.sql       # clean layer: types, store key, deduplication
│   ├── 02_check_clean.sql        # clean layer quality checks
│   ├── 02_investigate_clean.sql  # one-off investigation of duplicates and conflicts
│   ├── 03_create_analytics.sql   # analytics layer: star schema
│   ├── 03_check_analytics.sql    # analytics layer reconciliation checks
│   ├── 03_investigate_basket.sql # one-off: why a basket product went missing
│   ├── 04_basket_by_chain.sql    # first answer: cheapest basket by chain
│   └── preview_basket_by_chain.sql
├── docker-compose.yml            # PostgreSQL 17
├── .env.example                  # database settings template (copy to .env)
├── requirements.txt
└── README.md
```

## How to run it

Requirements: Docker Desktop and Python 3.

1. **Start the database.** Copy `.env.example` to `.env`, set a password, then:
   ```bash
   docker compose up -d
   ```
2. **Get the data.** Download the fortnight files from the *Programa Quién es quién en los precios* dataset on datos.gob.mx and save them in `data/raw/` named by the dates they contain: `qqp_YYYY_MM_qN.csv` (`q1` = days 1–15, `q2` = 16–end). Files then load in date order.
3. **Load and transform:**
   ```bash
   pip install -r requirements.txt
   docker compose exec -T postgres psql -U despensa -d despensa < sql/01_create_raw.sql
   python scripts/load_raw.py
   docker compose exec -T postgres psql -U despensa -d despensa < sql/02_create_clean.sql
   docker compose exec -T postgres psql -U despensa -d despensa < sql/03_create_analytics.sql
   ```
4. **Check and query:**
   ```bash
   docker compose exec -T postgres psql -U despensa -d despensa < sql/02_check_clean.sql
   docker compose exec -T postgres psql -U despensa -d despensa < sql/03_check_analytics.sql
   docker compose exec -T postgres psql -U despensa -d despensa < sql/04_basket_by_chain.sql
   ```

On Windows PowerShell, replace `< file.sql` with `Get-Content file.sql |` at the start of the command.

Data files are not included in the repository: they are hundreds of MB each and are published by Profeco.

## Author

**Armando Antillón Pérez** · Computer Engineer (UNAM) · [LinkedIn](https://www.linkedin.com/in/armando-antillon-perez-98741b287)

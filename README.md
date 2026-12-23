# How much does a grocery basket really cost in Mexico?

[![CI](https://github.com/AntillonArmando/precios-despensa-mx/actions/workflows/ci.yml/badge.svg)](https://github.com/AntillonArmando/precios-despensa-mx/actions/workflows/ci.yml)

A data pipeline that turns Profeco's public retail price data into answers anyone can use: where is my grocery list cheapest, and how much have prices really gone up?

Status: v1 complete. The pipeline runs end to end on the 9 fortnights Profeco has published for 2026 (5.3M prices) in about 6 minutes, orchestrated with Airflow and tested in CI. Next: moving it to Azure (see the [roadmap](#roadmap)).

## The problem

Every two weeks, Mexico's consumer protection agency (Profeco) publishes hundreds of thousands of retail prices through its *Quién es Quién en los Precios* program. The data is public, but it is hard to use:

- One file per fortnight, around 666,000 rows and 590 MB in memory, published months after the prices were collected.
- No product or store IDs. Products and stores have to be identified by combining several free-text columns.
- Product sizes are free text (`"Bolsa 20+2 Piezas. 561 Gr."`, `"Paquete C/18 Blanco"`), so prices cannot be compared directly.
- The same price can appear in more than one catalog, which double-counts it in averages.

This project builds a pipeline that ingests, cleans and models that data so the questions above can be answered reliably.

## Questions it answers

1. Which store chain has the cheapest basket in Mexico City?
2. How do supermarkets compare with traditional markets (*mercados*)?
3. How has the price of each product changed across 2026?
4. Did my basket go up more or less than official inflation?
5. Where should I buy my groceries? ([short answer](#conclusion-where-to-shop))

## Architecture

```mermaid
%%{init: {"flowchart": {"nodeSpacing": 25, "rankSpacing": 45}}}%%
flowchart TB
    subgraph SRC[Source]
        A[Profeco price files, datos.gob.mx<br/>one CSV per fortnight]
    end

    subgraph LAND[Landing zone]
        B[data/inbox<br/>files dropped by hand]
        C[ingest_inbox.py<br/>checks name, header and MD5]
        R[inbox/rejected]
    end

    subgraph PG[PostgreSQL 17, built with SQL]
        D[raw<br/>rows as text, incremental by SHA-256]
        E[clean<br/>decoded, typed, deduplicated]
        F[analytics star schema<br/>fact_price + store, product, date]
        G[serving<br/>small pre-aggregated tables]
    end

    subgraph ORCH[Orchestration, Airflow]
        O[Weekly DAG<br/>one task per step]
        Q[Quality gates after clean,<br/>analytics and serving]
        X[Pipeline stops]
    end

    subgraph OUT[Reporting]
        H[serving/*.csv<br/>versioned in git]
        I[Power BI dashboard<br/>4 pages]
    end

    A -->|manual download| B
    B --> C
    C --> D
    C -.->|invalid file| R
    D --> E
    E --> F
    F --> G
    G --> H
    H --> I
    O -.-> C
    Q -.-> PG
    Q -.->|a gate fails| X

    classDef source fill:#ffffff,stroke:#9ca3af,color:#111827
    classDef ingest fill:#dbeafe,stroke:#2563eb,color:#1e3a8a
    classDef raw fill:#f6dcc6,stroke:#b4632d,color:#5a2d0c
    classDef clean fill:#e2e8f0,stroke:#64748b,color:#1e293b
    classDef gold fill:#fde68a,stroke:#b45309,color:#78350f
    classDef orch fill:#ede9fe,stroke:#7c3aed,color:#4c1d95
    classDef serve fill:#dcfce7,stroke:#16a34a,color:#14532d
    classDef alert fill:#fee2e2,stroke:#dc2626,color:#7f1d1d

    class A source
    class B,C ingest
    class D raw
    class E clean
    class F,G gold
    class O,Q orch
    class H,I serve
    class R,X alert

    style SRC fill:#f9fafb,stroke:#d1d5db,color:#374151
    style LAND fill:#eff6ff,stroke:#93c5fd,color:#1e3a8a
    style PG fill:#fffbeb,stroke:#fcd34d,color:#78350f
    style ORCH fill:#f5f3ff,stroke:#c4b5fd,color:#4c1d95
    style OUT fill:#f0fdf4,stroke:#86efac,color:#14532d
```

Blue is the landing zone; brown, gray and yellow are the raw, clean and modeled layers in PostgreSQL; purple is orchestration, green is what the dashboard reads and red is where bad files or failed checks end up. Dashed lines are side flows.

Details and the evidence behind each decision: [`docs/architecture.md`](docs/architecture.md).

Tools: Python (psycopg, pytest), PostgreSQL 17, Apache Airflow, Docker Compose, Power BI, GitHub Actions.

Performance: the clean build was profiled with `EXPLAIN (ANALYZE, BUFFERS)` and cut from ~13 to ~4 minutes (-69%) by normalizing text once per distinct value instead of once per row, verified row for row against the previous output. Method and numbers: [`docs/architecture.md#performance`](docs/architecture.md#performance).

## Results: 2026 in Mexico City

Nine fortnights published by Profeco (January to July 2026), 15 everyday products. The price of each product in a fortnight is the median of all its prices in Mexico City grocery stores, markets and tortilla shops.

### The basket got 2.6% cheaper

![Basket total per fortnight](docs/img/basket_total_2026.png)

The basket went from $474.40 (early January) to $462.30 (late July), with its lowest point in late June ($440.73, -7.1%). Profeco did not publish the first half of February, March or April, so the dashed line is not data.

### Official inflation went up while the basket went down

Between the same two fortnights, Mexico's consumer price index (INPC) went from 143.466 to 145.246, a 1.2% increase ([INEGI, January](https://www.inegi.org.mx/contenidos/saladeprensa/boletines/2026/inpc/inpc_1q2026_01.pdf) and [July](https://www.inegi.org.mx/contenidos/saladeprensa/boletines/2026/inpc/inpc_2q2026_08.pdf) bulletins). The basket fell 2.6% in that time, a gap of 3.8 percentage points.

This does not mean official inflation is wrong. The INPC is national and covers all household spending, including rent, transport and services; the basket is 15 foods in Mexico City, where eggs, chicken and tomato happened to get cheaper.

### Fresh food drives the change; packaged goods barely move

![Product prices indexed to January](docs/img/products_index_2026.png)

| Product | Jan Q1 (MXN) | Jul Q2 (MXN) | Change |
| --- | --- | --- | --- |
| Potato (1 kg) | 30.90 | 50.90 | +64.7%, rising all year |
| Eggs (18) | 57.50 | 41.00 | -28.7% |
| Whole chicken (1 kg) | 49.20 | 36.00 | -26.8% |
| Tomato (1 kg) | 22.00 | 16.85 | -23.4%, after peaking at $54.75 in May (+149%) |
| Sliced bread | 54.00 | 54.00 | 0.0% (range 0.6% all year) |
| Vegetable oil | 29.50 | 29.90 | +1.4% (range 1.7%) |

The basket got cheaper because eggs and chicken fell more than potatoes rose. A stable total hides large moves that cancel out.

### No chain is always the cheapest

Only chains that sell all 15 products in a fortnight are ranked in it.

| Chain | Stores sampled | Times cheapest | Average rank (of 6) | Average basket (MXN) |
| --- | --- | --- | --- | --- |
| Chedraui Selecto | 1 | 4 of 8 | 2.1 | 452.34 |
| Chedraui | 2 | 3 of 9 | 2.7 | 455.81 |
| Mega Soriana | 5 | 1 of 9 | 2.9 | 463.98 |
| Hipermercado Soriana | 14 to 16 | 1 of 9 | 3.3 | 466.47 |
| Wal-mart | 13 to 14 | 0 of 9 | 4.6 | 471.86 |
| Soriana Super | 2 | 0 of 9 | 5.0 | 472.82 |

The average basket uses only the 8 fortnights in which all six chains are ranked, so every chain is compared over the same dates. Stores sampled are the Mexico City branches Profeco visited each fortnight.

An earlier version of this README, based on a single fortnight (July Q1), named Hipermercado Soriana the cheapest chain. With the full history it ranked first only once, so one snapshot was not enough.

### Conclusion: where to shop

| If you want | Go to | What the data shows | Confidence |
| --- | --- | --- | --- |
| Everything in one trip | Chedraui Selecto or Chedraui | $452 and $456 on average, $8 to $20 less than the other chains. The $3 between them is a tie: each was cheaper in 4 of 8 fortnights | Medium: consistent, but only 3 stores (Universidad, Plaza América and Ánfora) |
| Everything in one trip, no Chedraui nearby | Mega Soriana or Hipermercado Soriana | $464 and $466 on average, $5 to $9 less than Wal-mart and Soriana Super | Medium: about 20 stores, small differences |
| Onion, potato, tomato and banana | Central de Abasto | Cheaper than supermarkets in all 9 fortnights, typically 25% to 58% less | Low: 1 or 2 stalls per product |
| Tortillas | Supermarket | $13.91 per kg on average, against $22.00 in tortilla shops, in all 9 fortnights | High: 70 or more shops of each type |

**Short answer:** for a single trip, the Chedraui stores in the sample were the cheapest, but choosing the chain saves at most about $20 (4%) on a $450 basket. Buying fresh produce at the Central de Abasto may save more, if the trip is worth it.

This compares prices only, not quality, distance or transport, and does not check whether Central de Abasto stalls require buying in bulk. With so few Chedraui branches, it describes those stores and not the whole chain.

### Caveats

- Profeco does not visit the same stores every fortnight (between 1,563 and 1,830 stores). Part of a change can come from which stores were visited, not only from prices. A next step is to repeat the analysis on stores present in every fortnight.
- Five fortnights are missing (February Q1, March and April).
- The basket uses one exact presentation per product; chains that sell a product only in another size are not ranked (v2 will compare price per kg/L).

Queries: [`sql/05_basket_over_time.sql`](sql/05_basket_over_time.sql), [`sql/04_basket_by_chain.sql`](sql/04_basket_by_chain.sql) and [`sql/07_where_to_shop.sql`](sql/07_where_to_shop.sql).

## Getting new data

New files are downloaded by hand, because datos.gob.mx blocks scripts. The rest is automatic: drop the file in `data/inbox/` without renaming it, and the next run checks it.

```mermaid
%%{init: {"flowchart": {"nodeSpacing": 40, "rankSpacing": 40}}}%%
flowchart TB
    A([Download the file in a browser<br/>b07_2026_q1.csv])
    B[(data/inbox)]
    N{Is it a Profeco<br/>file name?}
    H{Does it have the<br/>expected columns?}
    M{Is it already<br/>loaded?}
    R[(data/inbox/rejected<br/>kept for review)]
    X([Deleted from the inbox])
    W[(data/raw<br/>qqp_2026_07_q1.csv)]
    P([Rest of the pipeline])

    A --> B
    B --> N
    N -->|yes| H
    H -->|yes| M
    M -->|no, new or changed| W
    W --> P
    N -->|no| R
    H -->|no| R
    M -->|yes, same MD5| X

    classDef manual fill:#ffedd5,stroke:#ea580c,color:#7c2d12
    classDef folder fill:#ccfbf1,stroke:#0d9488,color:#134e4a
    classDef check fill:#e0e7ff,stroke:#4f46e5,color:#312e81
    classDef rejected fill:#ffe4e6,stroke:#e11d48,color:#881337
    classDef skipped fill:#f3f4f6,stroke:#9ca3af,color:#374151

    class A manual
    class B,W,P folder
    class N,H,M check
    class R rejected
    class X skipped
```

Code: [`scripts/ingest_inbox.py`](scripts/ingest_inbox.py).

## Dashboard (Power BI)

Four pages built on the [serving layer](sql/06_create_serving.sql): small CSV files in [`serving/`](serving/) that the pipeline exports after every run, so the dashboard never needs access to the database.

| Basket | Products |
| --- | --- |
| ![Basket page](docs/img/dashboard_basket.png) | ![Products page](docs/img/dashboard_products.png) |
| **Chains** | **Store types** |
| ![Chains page](docs/img/dashboard_chains.png) | ![Store types page](docs/img/dashboard_storetypes.png) |

The report is stored as a Power BI project (PBIP) in [`dashboard/`](dashboard/): the semantic model in TMDL and every visual in JSON, so changes to measures and visuals show up in git diffs like any other code.

Tables of different products have no totals, since an average of medians is not a real price. Lines are straight rather than smoothed, and the fortnights Profeco did not publish show up as gaps. The store type page shows how many stores sit behind every price, because Profeco records 66 to 91 supermarkets per product but 8 or fewer markets. Numbers are read with the `en-US` culture, so `474.40` does not turn into 47,440 on a Spanish-language Windows.

To open it, open `dashboard/despensa.pbip` in Power BI Desktop, set the `ServingFolder` parameter to the `serving/` folder of your clone and refresh.

## Tests

[`tests/`](tests/) runs the real SQL files against 8 hand-made rows in [`tests/fixtures/raw/`](tests/fixtures/raw/), each one reproducing a problem found in Profeco's data: a whole file in a broken encoding, accents replaced by `?`, extra columns, a price listed in two catalogs, two different prices for the same product on the same day, and a genuine accent that must not be touched.

23 tests check the loader (idempotent, incremental, strict about the file format), the landing zone, the clean layer (decoding, repair, one `store_id` per store across three spellings, deduplication, idempotent rebuild), analytics (conflicts resolved by the median, reconciliation) and serving (byte-identical exports).

They run on every push in GitHub Actions against a throwaway PostgreSQL 17, and locally with `pytest`. They create and drop their own `despensa_test` database and never touch the project data.

## Scope (v1)

| Decision | Choice |
| --- | --- |
| Data | Profeco *Quién es Quién en los Precios*, open data from datos.gob.mx |
| Period | All 2026 fortnights |
| Geography | Whole country stored; analysis focused on Mexico City |
| Catalogs | Basic goods, fruits and vegetables, markets, fish and seafood, PACIC |
| Basket | 15 everyday products with a fixed size (eggs, milk, tortillas, beans, rice, oil, sugar, pasta, sliced bread, tuna, chicken, tomato, onion, potato, banana) |

v2 will normalize product sizes to compare prices per kilo or liter.

## Key findings

The source text is not consistent between files, and it silently breaks comparisons over time. January and February arrived in a broken encoding (`Benito Juµrez`, `Azécar`), June replaced accented letters with `?` in ~350,000 rows per file (`Coyoac?n`), and catalog names changed spelling mid-year. Left alone, about half of the 4,481 "stores" were the same store split by spelling, and the basket could not find sugar, tuna or tortillas in some months. The pipeline decodes the broken files with a fixed, validated rule and repairs `?` only when exactly one correct value exists elsewhere in the data. The result is 2,296 stores and the full basket in all 9 fortnights. Details: [`docs/architecture.md`](docs/architecture.md#source-text-damage).

From exploring the data (full notes in [`docs/exploration_notes.md`](docs/exploration_notes.md)):

- Text search is unreliable: searching "pan" (bread) returns panty liners and panela cheese; "papa" (potato) returns papaya.
- The same product is split by spelling: `Spaghetti No. 5` and `Spaghetti` are likely the same item, which skews any "most common" metric.
- About 1.6% of rows are the same price repeated in two catalogs (85,682 across the year).
- 0.13% of prices conflict: same product, store and day with two prices. Stable across all fortnights, so it is tracked as a quality metric.
- 31% of rows have no brand (`S/M`): technically filled, effectively null.
- Store coordinates are sometimes wrong: two Mega Soriana branches 12 km apart share the same coordinates.
- The mean price ($556 MXN) is misleading, inflated by TVs and appliances; the median is $59.90.

## Roadmap

- [x] Explore the source data and document its problems
- [x] Define scope and the v1 basket
- [x] Design the architecture (layers, keys, deduplication), see [`docs/architecture.md`](docs/architecture.md)
- [x] Validate the store key against the data
- [x] Load raw data into PostgreSQL running in Docker
- [x] Build the clean layer (types, store key, deduplication)
- [x] Build the analytics layer (star schema)
- [x] First answer: cheapest basket by chain in Mexico City
- [x] Load the full 2026 history (9 fortnights) and fix source text damage
- [x] Basket price over time, by product and by chain
- [x] Incremental loads per fortnight (SHA-256 per file)
- [x] Data quality checks (SQL, run after every build)
- [x] One-command pipeline with quality gates (`scripts/run_pipeline.py`)
- [x] Profile and optimize the clean build: from 13 to 4 minutes, same output row for row
- [x] Orchestration (Airflow)
- [x] Serving layer (pre-aggregated CSV files for dashboards)
- [x] Power BI dashboard (PBIP, versioned as code)
- [x] Test suite on fixture data + CI (GitHub Actions)
- [x] Landing zone for new files (validated before they reach `data/raw/`)
- [ ] Move to Azure
- [ ] v2: normalize product sizes (price per kg/L)

## Repository structure

```
├── dashboard/                    # Power BI project (PBIP): model in TMDL, visuals in JSON
├── airflow/                      # Airflow image (Dockerfile)
├── dags/                         # Airflow DAG
├── data/inbox/                   # landing zone for downloaded files (not versioned)
├── data/raw/                     # source CSVs (not versioned)
├── serving/                      # small CSV files the dashboards read (versioned)
├── docs/
│   ├── img/                      # charts used in this README
│   ├── exploration_notes.md      # data profiling findings and scope decisions
│   └── architecture.md           # layers, keys, deduplication, conflicts, checks
├── scripts/
│   ├── run_pipeline.py           # one command: inbox, raw, clean, analytics, serving, with gates
│   ├── load_raw.py               # incremental, idempotent loader: CSV to raw.prices
│   ├── profile_clean.py          # times every statement of the clean build (rolled back)
│   ├── export_serving.py         # serving schema to serving/*.csv
│   ├── ingest_inbox.py           # validates files in data/inbox/ and moves them to data/raw/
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
│   ├── 04_basket_by_chain.sql    # cheapest basket by chain, one fortnight
│   ├── 05_basket_over_time.sql   # basket, products and chains across 2026
│   ├── 06_create_serving.sql     # serving layer: small tables for dashboards
│   ├── 07_where_to_shop.sql      # conclusion: chains and store types compared
│   └── preview_basket_by_chain.sql
├── LICENSE
├── CLAUDE.md                     # project conventions for Claude Code
├── tests/                        # pytest suite + fixture CSVs (run in CI)
├── .github/workflows/ci.yml      # tests on every push
├── docker-compose.yml            # PostgreSQL 17, plus Airflow under the airflow profile
├── .env.example                  # database settings template (copy to .env)
├── requirements.txt
├── requirements-dev.txt          # pytest
└── README.md
```

## How to run it

Requirements: Docker Desktop and Python 3.

1. **Start the database.** Copy `.env.example` to `.env`, set a password, then:
   ```bash
   docker compose up -d
   ```
2. **Get the data.** Download the fortnight files from the *Programa Quién es quién en los precios* datasets on datos.gob.mx and drop them, without renaming them, into `data/inbox/` (see [Getting new data](#getting-new-data)).
3. **Run the pipeline** (loads new files, builds `clean` and `analytics`, and stops if any quality gate fails):
   ```bash
   pip install -r requirements.txt
   python scripts/run_pipeline.py
   ```
   Add `--force` to reload every file. To run it on a schedule instead, start Airflow with `docker compose --profile airflow up -d` and open http://localhost:8080.
4. **Query the results:**
   ```bash
   docker compose exec -T postgres psql -U despensa -d despensa < sql/04_basket_by_chain.sql
   docker compose exec -T postgres psql -U despensa -d despensa < sql/05_basket_over_time.sql
   ```

On Windows PowerShell, replace `< file.sql` with `Get-Content file.sql |` at the start of the command.

Tests: `pip install -r requirements-dev.txt` and `pytest`.

Data files are not included in the repository: they are hundreds of MB each and are published by Profeco.

## License

Code under the [MIT License](LICENSE). The price data belongs to Profeco.

## Author

**Armando Antillón Pérez** · Computer Engineering, UNAM (degree expected 2027) · [LinkedIn](https://www.linkedin.com/in/armando-antillon-perez-98741b287)

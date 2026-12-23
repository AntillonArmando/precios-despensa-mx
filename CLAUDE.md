# CLAUDE.md

Guidance for Claude Code in this repository.

## What this project is

A data pipeline that turns Profeco's public retail price data (Quien es Quien en los Precios, QQP) into answers about grocery prices in Mexico City: how much a fixed 15-item basket costs, how it changes over 2026, and which store chain is cheapest.

Stack: Python 3.13 (psycopg 3, python-dotenv, pandas), PostgreSQL 17 in Docker, plain SQL for every transformation. No ORM, no dbt (yet).

## Layers

| Schema | Built by | Contents |
| --- | --- | --- |
| `raw` | `scripts/load_raw.py` + `sql/01_create_raw.sql` | CSV rows as TEXT, plus `source_file` and `loaded_at`. `raw.load_log` keeps a SHA-256 per file for incremental loads |
| `clean` | `sql/02_create_clean.sql` | CP850 decoding (Jan/Feb files) and `?` text repair, both done once per distinct value (`value_map`, `final_map`), typing, `store_id` (md5, 12 chars), deduplication. `clean.text_repairs` records every repair |
| `analytics` | `sql/03_create_analytics.sql` | Star schema: `fact_price`, `dim_store`, `dim_product`, `dim_date`, plus `basket_v1` |

Reasoning behind each step: `docs/architecture.md`. Data quirks: `docs/exploration_notes.md`.

## Commands (run from the repo root, PowerShell)

```powershell
docker compose up -d                       # start PostgreSQL (container despensa_db)
python -u scripts\run_pipeline.py          # inbox -> raw -> clean -> analytics -> serving, with gates
python -u scripts\run_pipeline.py --force  # reload every raw file
python -u scripts\profile_clean.py         # time every statement of the clean build (rolled back)
pytest -v                                  # 23 tests on fixture data, in a throwaway despensa_test database
docker exec despensa_db psql -U despensa -d despensa -c "select count(*) from analytics.fact_price;"
```

A full run takes ~6 minutes (clean ~4, analytics ~1.5). See docs/architecture.md#performance before changing the clean build.

## Expected numbers (2026, 9 fortnights)

- raw: 5,349,685 rows; clean: 5,263,871; analytics.fact_price: 5,256,978
- 2,296 stores after text repair
- Every quality gate in `run_pipeline.py` must PASS. If a change moves these numbers, explain why before keeping it.

## New data

datos.gob.mx blocks automated clients (Akamai, HTTP 403). Do not try to get around it (no browser impersonation). New files are downloaded by hand into `data/inbox/`; `scripts/ingest_inbox.py` validates them and moves them into `data/raw/`.

## Rules

- Everything public is in English: code, comments, SQL, docs, README, commit messages, table and column names.
- Never commit `.env` (database password) or anything under `data/` (source CSVs, local outputs). Both are gitignored; keep it that way.
- Every build must be idempotent: running it twice gives the same result.
- SQL files are ASCII only. Write non-ASCII characters with `chr()`.
- Do not invent data or repairs. A text repair must come from a value actually seen in the data.
- Prefer the median over the mean for prices.
- Diagnostic scripts must not change the database (run inside a transaction and roll back).
- Measure before optimizing; report timings before and after.
- Every change must keep `pytest` green (it also runs in GitHub Actions). Never fix a failing test by weakening it without understanding why it failed.

## Roadmap

1. Move to Azure.
2. Streamlit public dashboard (optional).
3. v2: normalize product sizes (price per kg/L).

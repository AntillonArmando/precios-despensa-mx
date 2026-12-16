-- Raw layer: source data exactly as received, plus load metadata.

CREATE SCHEMA IF NOT EXISTS raw;

-- One row per row of a source CSV. Every column is TEXT on purpose:
-- a malformed value must never break the load. Types are fixed in `clean`.
CREATE TABLE IF NOT EXISTS raw.prices (
    producto          TEXT,
    presentacion      TEXT,
    marca             TEXT,
    categoria         TEXT,
    catalogo          TEXT,
    precio            TEXT,
    fecha_registro    TEXT,
    cadena_comercial  TEXT,
    giro              TEXT,
    nombre_comercial  TEXT,
    direccion         TEXT,
    estado            TEXT,
    municipio         TEXT,
    latitud           TEXT,
    longitud          TEXT,
    folio             TEXT,       -- only in some files (June 2026)
    cv_producto       TEXT,       -- only in some files (June 2026)
    cv_marca          TEXT,       -- only in some files (June 2026)
    source_file       TEXT        NOT NULL,
    loaded_at         TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- For databases created before June 2026 columns existed: add them.
-- IF NOT EXISTS makes this safe to run on new and old databases alike.
ALTER TABLE raw.prices
    ADD COLUMN IF NOT EXISTS folio       TEXT,
    ADD COLUMN IF NOT EXISTS cv_producto TEXT,
    ADD COLUMN IF NOT EXISTS cv_marca    TEXT;

-- Speeds up deleting one file's rows when it is reloaded.
CREATE INDEX IF NOT EXISTS idx_raw_prices_source_file
    ON raw.prices (source_file);

-- Load control: which files were loaded, when, and how many rows.
CREATE TABLE IF NOT EXISTS raw.load_log (
    source_file  TEXT        PRIMARY KEY,
    row_count    INTEGER     NOT NULL,
    loaded_at    TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- File fingerprint (SHA-256). Lets the loader skip files that were already
-- loaded and have not changed: incremental loads.
ALTER TABLE raw.load_log
    ADD COLUMN IF NOT EXISTS file_sha256 TEXT;

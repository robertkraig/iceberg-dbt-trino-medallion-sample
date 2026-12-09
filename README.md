# Local Iceberg + dbt + Trino Demo

Vendor CSV files land as-is in an S3 bucket. Trino reads them in place and dbt turns them
into Iceberg tables in a **raw → bronze → silver → gold** medallion: incremental loads with
row-hash deduplication, `MERGE`-based change capture, Iceberg snapshots/time travel and an
SCD2 history table. Storage is RustFS (S3-compatible) and the catalog is Iceberg REST.
The SQL is Trino dialect, the same engine family as Amazon Athena (and close to Snowflake).

```text
s3://raw/<table>/load_date=YYYY-MM-DD/<file>.csv     vendor deliveries, untouched
        │  read in place as hive.raw.<table>  (external CSV tables, load_date from the path)
        ▼
iceberg.bronze.*   append-only; one row per distinct row hash (SHA-256 of the business columns)
        │  latest version per key; only new / hash-changed rows are MERGEd
        ▼
iceberg.silver.*   typed, partitioned, sorted current state (+ silver.orders_history, SCD2)
        │
        ▼
iceberg.gold.*     business-level report views
```

## Prerequisites

- Docker with Compose
- [uv](https://docs.astral.sh/uv/) (installs Python, dbt-core, dbt-trino and boto3; no Java needed)

## Quick start

```bash
make up      # RustFS + Iceberg REST + Trino; uploads seed/data/raw/ into s3://raw
make build   # s3://raw -> bronze -> silver -> gold, plus data tests
make query   # print each gold view via the Trino CLI
make demo    # replay the deliveries one at a time and show incremental steps + snapshots
make down
```

If your Docker CLI only has the standalone `docker-compose` binary:
`make up COMPOSE="docker-compose -f compose.yml"` (same for `query`, `upload`, `down`, etc.).

Services:
- Trino on `http://localhost:8088` (JDBC below)
- Iceberg REST catalog on `http://localhost:8181`
- RustFS S3 API on `http://localhost:9000`, buckets `raw` (vendor files) and `warehouse` (Iceberg)
- RustFS Console on `http://localhost:9001/rustfs/console/` (user: `admin`, pass: `password`)

## Local state (`./data/`)

Service state lives in `./data/` (gitignored), so tables and history survive `make down`:

| Path | What |
|---|---|
| `data/rustfs/` | RustFS buckets: `raw` (vendor files), `warehouse` (Iceberg data/metadata, Hive metastore) |
| `data/iceberg-rest/iceberg_catalog.db` | Iceberg REST catalog's table registry (SQLite) |

To start completely fresh: `make down && rm -rf data && make up`. Delete both together: the
catalog and the bucket must agree on which tables exist.

## The raw bucket

`seed/data/raw/` in the repo is the stand-in for the vendor: it mirrors `s3://raw` and holds three sample deliveries
(2026-01-06, 2026-01-21, 2026-02-11). `make up` / `make upload` sync it into the bucket.
In real use the vendor drops files there; nothing in this repo modifies them.

```text
s3://raw/orders/load_date=2026-01-06/orders.csv
s3://raw/orders/load_date=2026-01-21/orders.csv
...
```

Every dbt run starts with `macros/register_raw_sources.sql` (on-run-start), which recreates the
external tables `hive.raw.<table>` from `models/raw/_sources.yml` and rescans partitions. So a
newly dropped `load_date=` folder is picked up by the next `make build`. Query raw directly:

```sql
SELECT load_date, "$path", * FROM hive.raw.orders;
```

The deliveries overlap like real extracts do: full re-sends of customers/products,
re-sent windows of orders/items/events, changed rows (order status, a customer's region,
a price drop) and an exact duplicate row inside one file.

## Incremental loads, hashes and snapshots

| Layer | How it loads | Duplicates |
|---|---|---|
| bronze | `incremental` / `append`, partitioned by `_load_date` | `_row_hash` = SHA-256 of all business columns. A hash already in bronze is never inserted again, so re-sent or duplicated rows are skipped; changed rows get a new hash and are kept as a new version |
| silver | `incremental` / `merge` on the business key | Only keys that are new or whose `_row_hash` differs from silver reach the `MERGE`. A delivery with no changes writes nothing and creates no Iceberg snapshot |
| silver.orders_history | dbt snapshot, `strategy: check` on `_row_hash` | New SCD2 version only when an order's hash changes |

`make demo` empties `s3://raw`, drops the Iceberg layers and replays the deliveries one by one.
After each drop it prints rows delivered, inserted into bronze, skipped as duplicates and merged
into silver, then the Iceberg snapshot list, the state of `silver.orders` at every snapshot,
the SCD2 history and every bronze version of each order. `make history` prints just the last part.

Explore it yourself in Trino:

```sql
-- every commit to silver.orders
SELECT snapshot_id, committed_at, operation, summary FROM iceberg.silver."orders$snapshots";

-- time travel
SELECT * FROM iceberg.silver.orders FOR VERSION AS OF <snapshot_id>;
SELECT * FROM iceberg.silver.orders FOR TIMESTAMP AS OF TIMESTAMP '2026-12-09 22:20:00 UTC';

-- SCD2 history and the hash-deduped versions behind it
SELECT order_id, status, dbt_valid_from, dbt_valid_to FROM iceberg.silver.orders_history;
SELECT order_id, status, _load_date, _row_hash, _source_file FROM iceberg.bronze.orders;
```

You can also step manually: `make load-batch DATE=2026-01-21` processes only deliveries up to
that date (the `load_date` dbt var), and `make rebuild` (`--full-refresh`) resets bronze/silver.

## Project layout

| Layer | Path | Trino object | Materialization |
|---|---|---|---|
| raw | `seed/data/raw/` → `s3://raw`, `models/raw/_sources.yml` | `hive.raw.*` | external CSV tables (dbt sources) |
| bronze | `models/bronze/bronze_*.sql` → `macros/bronze_ingest.sql` | `iceberg.bronze.*` | incremental append |
| silver | `models/silver/silver_*.sql` + `_silver.yml` (tests) | `iceberg.silver.*` | incremental merge |
| silver history | `snapshots/_snapshots.yml` | `iceberg.silver.orders_history` | dbt snapshot (SCD2) |
| gold | `models/gold/gold_*.sql` | `iceberg.gold.*` | view |

Macros:
- `register_raw_sources`: on-run-start; (re)creates `hive.raw.*` and syncs partitions.
- `bronze_ingest`, `row_hash`, `ingestion_metadata`: hash, dedupe and stamp `_load_date`,
  `_row_hash`, `_source_file`, `_ingested_at`, `_batch_id`, `_source` on bronze rows.
- `latest_by_key`, `only_new_or_changed`: silver's watermark, latest-per-key and hash comparison.
- `generate_schema_name` / `generate_alias_name`: `+schema` used as-is; layer prefix stripped from
  table names (`silver_orders` becomes `iceberg.silver.orders`).

Trino catalogs (`trino/etc/catalog/`): `iceberg` (REST catalog, all medallion tables) and
`hive` (file metastore, read-only window onto `s3://raw`).

## Make targets

| Target | Does |
|---|---|
| `make upload` | Sync `seed/data/raw/` into `s3://raw` |
| `make build` | `dbt build`: ingest new raw rows, merge silver, snapshot, gold, tests |
| `make demo` / `make history` | Incremental walkthrough / just the snapshot views |
| `make load-batch DATE=…` | Build using deliveries up to `DATE` only |
| `make load` | bronze + silver only |
| `make rebuild` | `dbt build --full-refresh` (resets bronze history) |
| `make run` / `make test` | `dbt run` / `dbt test` |
| `make query` | `SELECT *` from each gold view through Trino |
| `make docs` | Generate and serve dbt docs (lineage graph) |
| `make trino-shell` | Trino CLI on `iceberg.silver` |

Connection settings can be overridden with `TRINO_HOST`, `TRINO_PORT`, `TRINO_USER`
(and `S3_ENDPOINT`, `S3_ACCESS_KEY`, `S3_SECRET_KEY` for the demo script).

## Connect from JetBrains / any JDBC client

- URL: `jdbc:trino://localhost:8088/iceberg/silver`
- User: any name (e.g. `trino`); password: leave blank (no authentication locally)

```sql
SELECT * FROM silver.orders LIMIT 10;
SELECT * FROM gold.top_customers;
SELECT * FROM hive.raw.orders;
```

# AGENTS Notes

## Repo Purpose
- Local Iceberg demo stack: RustFS (S3-compatible, replaced MinIO) + Iceberg REST + Trino, with a dbt project (dbt-trino adapter).
- Vendor CSVs sit as-is in `s3://raw`; dbt (executed by Trino) builds bronze/silver/gold Iceberg tables from them.
- Trino is the only compute engine. No Spark, no Java on the host.

## Commands That Matter
- Start core services (also uploads `seed/data/raw/` to `s3://raw`): `make up`
- Stop services cleanly (also removes orphan containers): `make down`. State persists in `./data/`.
- Start completely fresh: `make down && rm -rf data && make up` (remove bucket and catalog together).
- Full pipeline: `make build`, then `make query`
- Incremental walkthrough: `make demo` (empties s3://raw, drops each delivery in turn); `make history`
- Pieces: `make upload`, `make load`, `make load-batch DATE=...`, `make run`, `make test`, `make rebuild`, `make docs`
- Trino helpers: `make trino-up`, `make trino-logs`, `make trino-shell`
- If `docker compose` is unavailable, pass `COMPOSE="docker-compose -f compose.yml"` to make.

## Source Of Truth
- raw: files in `seed/data/raw/<table>/load_date=YYYY-MM-DD/<file>.csv` (mirrors `s3://raw`). Never rewrite delivered files.
  Columns are declared in `models/raw/_sources.yml` in CSV header order (positional); all VARCHAR.
  `macros/register_raw_sources.sql` (on-run-start) recreates `hive.raw.*` and syncs partitions every run.
- bronze: `models/bronze/bronze_*.sql` = `{{ bronze_ingest('<table>') }}`. Append-only, dedupe by `_row_hash`. Never transform here.
- silver: `models/silver/silver_*.sql`. The only place column types, partitioning and sort order are defined
  (`config(properties={"partitioning": ..., "sorted_by": ...})`, Trino Iceberg syntax). Incremental MERGE on the
  business key; `only_new_or_changed` filters to new/hash-changed rows.
- silver history: `snapshots/_snapshots.yml` (SCD2 on `_row_hash`).
- gold: `models/gold/gold_*.sql` (views). Read from silver only, via `{{ ref() }}`.
- Keep tests in `models/silver/_silver.yml` and `models/bronze/_bronze.yml` in step when changing keys.

## Important Wiring / Naming
- Trino catalogs: `iceberg` (REST; schemas bronze/silver/gold) and `hive` (file metastore under
  `s3://warehouse/_hive_metastore`; schema `raw`, external CSV tables only).
- Object store hostname inside compose is `rustfs` (`http://rustfs:9000`), used by the REST catalog and both Trino catalogs.
- Node names are prefixed by layer (`bronze_`, `silver_`, `gold_`) for uniqueness;
  `macros/generate_alias_name.sql` strips it, so `silver_orders` -> `iceberg.silver.orders`.
- `macros/generate_schema_name.sql` makes `+schema` literal (no target-schema prefix).
- dbt var `load_date` (default `9999-12-31`) limits which deliveries bronze reads.
- Trino endpoint is `localhost:8088` (profile in `profiles.yml`, run with `--profiles-dir .`). No password.

## Gotchas
- `./data/` is reserved for local service state (gitignored): `data/rustfs` (buckets) and
  `data/iceberg-rest/iceberg_catalog.db` (catalog). Sample input lives in `seed/data/raw/`, never in `./data/`.
- The REST catalog's SQLite must keep `CATALOG_CLIENTS: "1"` in compose: with 2 pooled connections,
  parallel dbt threads deadlock on the write lock (SQLITE_BUSY / "Unknown failure" from Trino).
- Adding a raw column: add it to the CSV header and `_sources.yml` in the same position, then `make rebuild`
  (bronze/silver schemas are fixed after creation; `on_schema_change` is the default `ignore`).
- Hive CSV tables read empty fields as `''`, not NULL; use `nullif(col, '')` before casting nullable columns.
- Iceberg in Trino only supports `timestamp(6)`; cast timestamps to `timestamp(6)`, not `timestamp`.
- `CREATE OR REPLACE` / `--full-refresh` keeps Iceberg snapshot history; `make demo` drops tables for a clean timeline.
- Trino heap is 1G (`trino/etc/jvm.config`) so it fits a 2 GiB Docker VM; 2G got OOM-killed (exit 137).
- MinIO images are no longer published; do not switch back to `minio/minio` / `minio/mc`.
- RustFS/Iceberg local credentials are hardcoded for dev (`admin` / `password`, region `us-east-1`).

## Dependency / Runtime
- Python via `uv`; dependencies are `dbt-core`, `dbt-trino`, `boto3` in `pyproject.toml` (locked in `uv.lock`).
- Validate changes with `make build` (runs the dbt data tests), `make query`, and `make demo`.

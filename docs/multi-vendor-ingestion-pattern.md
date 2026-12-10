# Multi-Vendor Ingestion Pattern (Iceberg Landing Zone)

This repo can scale from a single CSV demo to a multi-tenant ingestion pattern where each vendor's source DB is replicated into Iceberg and queried centrally.

## Goal

- Decouple analytics from slow/under-indexed vendor databases.
- Pull only required source tables into a local "landing zone".
- Standardize queries against Iceberg instead of vendor-specific systems.

## Recommended Data Flow

1. Extract from vendor DB (scheduled job).
2. Write raw snapshots/incrementals to landing storage (S3 / RustFS locally), ideally as Parquet.
3. Register/merge into Iceberg tenant namespace.
4. Run normalized SQL as dbt models (`models/gold/*.sql`) through Trino against Iceberg.
5. Serve consumers via Trino (`jdbc:trino://localhost:8088/iceberg/silver` in this repo).

## Tenant Model

- Use one namespace per vendor/tenant.
- Pattern:
  - `iceberg.<tenant>.orders`
  - `iceberg.<tenant>.order_items`
  - `iceberg.<tenant>.customers`
- Keep table names consistent across tenants whenever possible.

## What to Automate

## 1) Vendor Onboarding Config

Create a machine-readable config per vendor (YAML/JSON) with:

- Connection secret reference (never commit secrets).
- Tenant id/namespace name.
- Source table list.
- Incremental key per table (`updated_at`, sequence id, etc.).
- Extract SQL template or table mapping.

## 2) DDL Capture + Table Provisioning

- Pull source metadata (columns/types/nullability).
- Map vendor types to Trino/Iceberg-compatible types.
- Generate dbt bronze + silver models (or a vendor-specific model folder) per table:
  - schema via `+schema: <tenant>` (dbt creates the Iceberg namespace)
  - types as `cast(...)` in the model; partitioning/sort via
    `config(properties={"partitioning": "ARRAY['month(order_date)']", "sorted_by": "ARRAY['order_id']"})`
- Generate the matching dbt tests (`not_null`, `unique`) from source nullability/keys.

## 3) Incremental Ingestion Jobs

- For each table, extract changed rows since last watermark.
- Write landed files to a deterministic path, e.g.:
  - `landing/<tenant>/<table>/ingest_date=YYYY-MM-DD/part-*.parquet`
- Load/merge into Iceberg table (dbt `incremental` models with `incremental_strategy='merge'`).
- Persist watermark/state per tenant+table.

## 4) Query Normalization

- Keep canonical analytics SQL as dbt models (as this repo does in `models/gold/`).
- Replace vendor DB references with `iceberg.<tenant>.<table>`.
- Standardize dialect to Trino SQL (portable to Athena); avoid source-specific functions.

## 5) Validation and Observability

- Per load, record:
  - extracted row count
  - loaded row count
  - min/max incremental key
  - load timestamp
- Add parity checks for key aggregates against source when onboarding.

## Partitioning / Performance Defaults

- Partition by time filters used most often (`day(order_date)` / `month(order_date)`).
- Bucket high-cardinality join keys if joins are heavy.
- Write sorted data on common filter/join keys.
- Periodically compact small files.

## Suggested Folder Convention

```text
docs/
  multi-vendor-ingestion-pattern.md
seed/data/raw/               # mirrors s3://raw/<table>/load_date=.../
models/
  raw/_sources.yml
  bronze/
  silver/
  gold/
  vendors/
    <tenant_a>/
      bronze/
      silver/
      gold/
state/
  watermarks/
```

## Practical Rollout Plan

1. Start with one vendor and 3-5 high-value tables.
2. Implement full incremental loop + validation.
3. Migrate a small query pack from source DB to Iceberg.
4. Tune partitioning/bucketing after real query profiling.
5. Repeat onboarding template for additional vendors.

## Repo-Specific Notes

- Current local stack is RustFS (S3) + Iceberg REST + Trino via `make up`.
- dbt (dbt-trino) owns all SQL: raw (`s3://raw` files via `hive.raw.*`) -> `models/bronze` -> `models/silver` -> `models/gold`.
- Demo schemas are per layer (`hive.raw`, `iceberg.bronze|silver|gold`); multi-tenant rollout could use `iceberg.<tenant>_<layer>`.

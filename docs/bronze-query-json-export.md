# Vendor DB -> Bronze -> Query -> JSON Export

This pattern treats Iceberg as a Bronze cache for vendor databases, then runs dbt models (executed by Trino) over Bronze tables and exports result sets to JSON for downstream systems.

## Architecture

1. Pull vendor tables from source systems into landing files (Parquet preferred, NDJSON acceptable).
2. Load landing data into Iceberg Bronze tables (multi-tenant namespaces if needed).
3. Run analytics/joins as dbt models executed by Trino (`models/gold/*.sql`).
4. Export query results as JSON payloads consumed by existing application flows.

## Why This Works

- Decouples heavy queries from vendor DB performance limits.
- Keeps source extraction and analytics compute separate.
- Reuses the existing SQL-file workflow already in this repo.
- Produces JSON outputs compatible with API/event pipelines.

## Bronze Table Guidance

- Keep Bronze close to source shape (minimal transformations).
- Add ingestion metadata columns when possible: `tenant_id`, `batch_id`, `ingested_at`.
- Partition by dominant time filters (for events, `event_year/event_month/event_day` is a good default).
- Bucket high-cardinality join keys when joins are frequent.

## Querying Bronze in This Repo

- Vendor CSVs sit as-is in `s3://raw/<table>/load_date=.../`, read in place as `hive.raw.*` (all VARCHAR, source shape).
- `models/bronze/` appends only rows whose `_row_hash` is new to `iceberg.bronze.*`, with `_load_date` / `_ingested_at` / `_batch_id` / `_source_file`.
- `models/silver/` builds typed, deduped tables; `models/gold/` holds the report views.
- Reference tables with `{{ ref('silver_events') }}`; dbt resolves it to `iceberg.silver.events`.

## Exporting Query Results to JSON

The report views are plain Trino objects, so any Trino client can export them.

NDJSON from the Trino CLI (one JSON object per line):

```bash
docker compose -f compose.yml exec -T trino trino --output-format JSON \
  --execute "SELECT * FROM iceberg.gold.purchase_order_details" \
  > exports/purchase_order_details.ndjson
```

From Python with the `trino` client (installed alongside dbt-trino):

```python
import json
import trino

conn = trino.dbapi.connect(host="localhost", port=8088, user="export", catalog="iceberg")
cur = conn.cursor()
cur.execute("SELECT * FROM gold.purchase_order_details")
cols = [c[0] for c in cur.description]
with open("exports/purchase_order_details.ndjson", "w") as f:
    for row in cur.fetchall():
        f.write(json.dumps(dict(zip(cols, row)), default=str) + "\n")
```

For large outputs, write them in Trino instead of pulling rows to the client, e.g. a dbt model
materialized as a table with `properties={"format": "'JSON'"}` in a Hive/S3 catalog, or `UNLOAD` on Athena.

## Operational Notes

- This repo runs analytics on silver/gold; querying bronze directly works too, but dedupe by key first (see `latest_by_key`).
- Keep query logic in dbt models, not embedded Python strings.
- Validate each export with row counts and batch metadata before publishing.

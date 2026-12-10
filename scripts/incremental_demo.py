"""Walk through incremental loads, hash dedupe and snapshots, one delivery at a time.

    uv run python scripts/incremental_demo.py            # reset + drop each delivery + history
    uv run python scripts/incremental_demo.py --history  # only print snapshot/history views

Reset empties s3://raw and drops the Iceberg layers. Then, per delivery date, it
uploads seed/data/raw/<table>/load_date=<date>/ into s3://raw as-is (simulating the
vendor drop), runs `dbt build`, and reports per table:
  delivered  rows in that day's files
  inserted   rows bronze appended (new row hashes)
  skipped    delivered - inserted (hash already in bronze, or duplicate within the file)
  merged     rows silver MERGEd (new keys or changed hashes)
"""

import argparse
import csv
import json
import os
import shutil
import subprocess
import sys
from pathlib import Path

import boto3
import trino

ROOT = Path(__file__).resolve().parent.parent
TABLES = ["customers", "products", "orders", "order_items", "events"]
LAYERS = ["raw", "bronze", "silver", "gold"]  # "raw" here = leftover Iceberg schema from older versions
DELIVERIES = ROOT / "seed" / "data" / "raw"
RAW_BUCKET = "raw"


def connect():
    return trino.dbapi.connect(
        host=os.getenv("TRINO_HOST", "localhost"),
        port=int(os.getenv("TRINO_PORT", "8088")),
        user=os.getenv("TRINO_USER", "demo"),
        catalog="iceberg",
    )


def query(conn, sql):
    cur = conn.cursor()
    cur.execute(sql)
    return cur.fetchall()


def scalar(conn, sql):
    return query(conn, sql)[0][0]


def print_table(headers, rows):
    rows = [["" if v is None else str(v) for v in r] for r in rows]
    widths = [max(len(h), *(len(r[i]) for r in rows)) if rows else len(h) for i, h in enumerate(headers)]
    line = "  ".join(h.ljust(w) for h, w in zip(headers, widths))
    print("  " + line)
    print("  " + "  ".join("-" * w for w in widths))
    for r in rows:
        print("  " + "  ".join(v.ljust(w) for v, w in zip(r, widths)))
    print()


def s3():
    return boto3.client(
        "s3",
        endpoint_url=os.getenv("S3_ENDPOINT", "http://localhost:9000"),
        aws_access_key_id=os.getenv("S3_ACCESS_KEY", "admin"),
        aws_secret_access_key=os.getenv("S3_SECRET_KEY", "password"),
        region_name="us-east-1",
    )


def delivery_files(load_date=None):
    """Local files mirroring s3://raw: seed/data/raw/<table>/load_date=<date>/<file>."""
    pattern = f"*/load_date={load_date or '*'}/*"
    return sorted(p for p in DELIVERIES.glob(pattern) if p.is_file())


def deliveries():
    return sorted({p.parent.name.split("=", 1)[1] for p in delivery_files()})


def delivered_counts():
    counts = {}
    for p in delivery_files():
        table, load_date = p.parent.parent.name, p.parent.name.split("=", 1)[1]
        with open(p, newline="") as f:
            rows = sum(1 for _ in csv.reader(f)) - 1  # minus header
        counts[(table, load_date)] = counts.get((table, load_date), 0) + rows
    return counts


def empty_raw_bucket(client):
    for page in client.get_paginator("list_objects_v2").paginate(Bucket=RAW_BUCKET):
        keys = [{"Key": o["Key"]} for o in page.get("Contents", [])]
        if keys:
            client.delete_objects(Bucket=RAW_BUCKET, Delete={"Objects": keys})


def upload_delivery(client, load_date):
    for p in delivery_files(load_date):
        key = p.relative_to(DELIVERIES).as_posix()
        client.upload_file(str(p), RAW_BUCKET, key)
        print(f"  dropped s3://{RAW_BUCKET}/{key}")


def dbt_build(label, full_refresh=False):
    dbt = shutil.which("dbt", path=str(Path(sys.executable).parent)) or "dbt"
    cmd = [dbt, "build", "--profiles-dir", "."]
    if full_refresh:
        cmd.append("--full-refresh")
    proc = subprocess.run(cmd, cwd=ROOT, capture_output=True, text=True)
    results = json.loads((ROOT / "target" / "run_results.json").read_text())
    statuses = [r["status"] for r in results["results"]]
    failed = [s for s in statuses if s not in ("success", "pass")]
    if proc.returncode != 0 or failed:
        print(proc.stdout[-4000:])
        sys.exit(f"dbt build failed ({label})")
    print(f"  dbt build ok ({len(statuses)} nodes)\n")
    return results["metadata"]["invocation_id"]


def reset(conn, client):
    print("== Reset: emptying s3://raw and dropping bronze/silver/gold (clean snapshot history)\n")
    empty_raw_bucket(client)
    for layer in LAYERS:
        if not query(conn, f"SELECT 1 FROM information_schema.schemata WHERE schema_name = '{layer}'"):
            continue
        for name, kind in query(
            conn,
            f"SELECT table_name, table_type FROM information_schema.tables WHERE table_schema = '{layer}'",
        ):
            what = "VIEW" if kind == "VIEW" else "TABLE"
            query(conn, f'DROP {what} IF EXISTS iceberg.{layer}."{name}"')


def step_report(conn, load_date, batch_id, delivered):
    rows = []
    for t in TABLES:
        n_delivered = delivered.get((t, load_date), 0)
        inserted = scalar(conn, f"SELECT count(*) FROM bronze.{t} WHERE _batch_id = '{batch_id}'")
        merged = scalar(
            conn,
            f"SELECT count(*) FROM silver.{t} WHERE _row_hash IN "
            f"(SELECT _row_hash FROM bronze.{t} WHERE _batch_id = '{batch_id}')",
        )
        rows.append([
            t,
            n_delivered,
            inserted,
            n_delivered - inserted,
            merged,
            scalar(conn, f"SELECT count(*) FROM bronze.{t}"),
            scalar(conn, f"SELECT count(*) FROM silver.{t}"),
            scalar(conn, f'SELECT count(*) FROM silver."{t}$snapshots"'),
        ])
    print_table(
        ["table", "delivered", "inserted", "skipped", "merged", "bronze_total", "silver_total", "silver_snapshots"],
        rows,
    )


def history(conn):
    print("== Iceberg snapshots of silver.orders (one per load that changed something)\n")
    snaps = query(
        conn,
        """SELECT snapshot_id, committed_at, operation,
                  element_at(summary, 'added-records'),
                  element_at(summary, 'added-position-deletes')
           FROM silver."orders$snapshots" ORDER BY committed_at""",
    )
    print_table(["snapshot_id", "committed_at", "operation", "added_rows", "deleted_rows"], snaps)

    print("== Time travel: silver.orders FOR VERSION AS OF each snapshot\n")
    rows = []
    for snapshot_id, committed_at, *_ in snaps:
        state = query(
            conn,
            f"SELECT order_id, status FROM silver.orders FOR VERSION AS OF {snapshot_id} ORDER BY order_id",
        )
        rows.append([snapshot_id, "  ".join(f"{o}={s}" for o, s in state)])
    print_table(["snapshot_id", "order_id=status"], rows)
    if snaps:
        print(f"  Try it:  SELECT * FROM iceberg.silver.orders FOR VERSION AS OF {snaps[0][0]};\n")

    print("== dbt snapshot silver.orders_history (SCD2, change detected by _row_hash)\n")
    print_table(
        ["order_id", "status", "_load_date", "dbt_valid_from", "dbt_valid_to"],
        query(
            conn,
            """SELECT order_id, status, _load_date, dbt_valid_from, dbt_valid_to
               FROM silver.orders_history ORDER BY order_id, dbt_valid_from""",
        ),
    )

    print("== bronze.orders: every distinct version once, keyed by _row_hash\n")
    print_table(
        ["order_id", "status", "_load_date", "_row_hash"],
        query(
            conn,
            """SELECT order_id, status, _load_date, substr(_row_hash, 1, 16) || '...'
               FROM bronze.orders ORDER BY order_id, _load_date""",
        ),
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--history", action="store_true", help="only print snapshot/history views")
    args = parser.parse_args()

    conn = connect()
    if not args.history:
        client = s3()
        reset(conn, client)
        dates = deliveries()
        delivered = delivered_counts()
        for i, d in enumerate(dates):
            print(f"== Delivery {i + 1}/{len(dates)}: load_date {d}" + ("  (initial full refresh)" if i == 0 else ""))
            upload_delivery(client, d)
            batch = dbt_build(d, full_refresh=(i == 0))
            step_report(conn, d, batch, delivered)
        print(f"== Vendor re-sends delivery {dates[-1]} (same files again: every hash is already in bronze)")
        upload_delivery(client, dates[-1])
        batch = dbt_build(f"re-send {dates[-1]}")
        step_report(conn, dates[-1], batch, delivered)
    history(conn)


if __name__ == "__main__":
    main()

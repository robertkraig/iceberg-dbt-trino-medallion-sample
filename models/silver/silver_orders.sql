{{ config(
    unique_key="order_id",
    properties={
        "partitioning": "ARRAY['month(order_date)', 'bucket(customer_id, 16)']",
        "sorted_by": "ARRAY['order_date', 'customer_id', 'order_id']",
    },
) }}

-- Current state of each order_id. Incremental: only new or hash-changed rows
-- from bronze are MERGEd, so every load that changes something is one Iceberg snapshot.
with latest as (
    select
        cast(order_id as bigint) as order_id,
        cast(customer_id as bigint) as customer_id,
        cast(order_ts as timestamp(6)) as order_ts,
        cast(order_date as date) as order_date,
        cast(status as varchar) as status,
        cast(total_amount as decimal(12, 2)) as total_amount,
        _row_hash,
        _load_date,
        _ingested_at
    from (
        {{ latest_by_key(ref('bronze_orders'), 'order_id') }}
    )
)

{{ only_new_or_changed('latest', 'order_id') }}

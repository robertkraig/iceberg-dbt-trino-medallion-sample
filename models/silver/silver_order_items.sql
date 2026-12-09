{{ config(
    unique_key="order_item_id",
    properties={
        "partitioning": "ARRAY['month(order_date)', 'bucket(order_id, 16)']",
        "sorted_by": "ARRAY['order_date', 'order_id', 'product_id']",
    },
) }}

-- Current state of each order_item_id. Incremental: only new or hash-changed rows
-- from bronze are MERGEd, so every load that changes something is one Iceberg snapshot.
with latest as (
    select
        cast(order_item_id as bigint) as order_item_id,
        cast(order_id as bigint) as order_id,
        cast(product_id as bigint) as product_id,
        cast(order_date as date) as order_date,
        cast(qty as integer) as qty,
        cast(unit_price as decimal(10, 2)) as unit_price,
        _row_hash,
        _load_date,
        _ingested_at
    from (
        {{ latest_by_key(ref('bronze_order_items'), 'order_item_id') }}
    )
)

{{ only_new_or_changed('latest', 'order_item_id') }}

{{ config(
    unique_key="product_id",
    properties={
        "partitioning": "ARRAY['bucket(product_id, 8)']",
        "sorted_by": "ARRAY['product_id']",
    },
) }}

-- Current state of each product_id. Incremental: only new or hash-changed rows
-- from bronze are MERGEd, so every load that changes something is one Iceberg snapshot.
with latest as (
    select
        cast(product_id as bigint) as product_id,
        cast(product_name as varchar) as product_name,
        cast(category as varchar) as category,
        cast(price as decimal(10, 2)) as price,
        cast(updated_at as timestamp(6)) as updated_at,
        _row_hash,
        _load_date,
        _ingested_at
    from (
        {{ latest_by_key(ref('bronze_products'), 'product_id') }}
    )
)

{{ only_new_or_changed('latest', 'product_id') }}

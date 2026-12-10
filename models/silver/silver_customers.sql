{{ config(
    unique_key="customer_id",
    properties={
        "partitioning": "ARRAY['day(signup_date)']",
        "sorted_by": "ARRAY['customer_id', 'signup_date']",
    },
) }}

-- Current state of each customer_id. Incremental: only new or hash-changed rows
-- from bronze are MERGEd, so every load that changes something is one Iceberg snapshot.
with latest as (
    select
        cast(customer_id as bigint) as customer_id,
        cast(customer_name as varchar) as customer_name,
        cast(signup_date as date) as signup_date,
        cast(region as varchar) as region,
        _row_hash,
        _load_date,
        _ingested_at
    from (
        {{ latest_by_key(ref('bronze_customers'), 'customer_id') }}
    )
)

{{ only_new_or_changed('latest', 'customer_id') }}

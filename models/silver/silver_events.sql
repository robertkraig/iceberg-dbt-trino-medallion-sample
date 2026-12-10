{{ config(
    unique_key="event_id",
    properties={
        "partitioning": "ARRAY['event_year', 'event_month', 'event_day', 'bucket(customer_id, 16)']",
        "sorted_by": "ARRAY['event_year', 'event_month', 'event_day', 'customer_id', 'event_ts']",
    },
) }}

-- Current state of each event_id. Incremental: only new or hash-changed rows
-- from bronze are MERGEd, so every load that changes something is one Iceberg snapshot.
with latest as (
    select
        cast(event_id as bigint) as event_id,
        cast(customer_id as bigint) as customer_id,
        cast(nullif(product_id, '') as bigint) as product_id,
        cast(nullif(order_id, '') as bigint) as order_id,
        cast(session_id as varchar) as session_id,
        cast(event_type as varchar) as event_type,
        cast(event_ts as timestamp(6)) as event_ts,
        cast(event_date as date) as event_date,
        cast(event_year as integer) as event_year,
        cast(event_month as integer) as event_month,
        cast(event_day as integer) as event_day,
        cast(quantity as integer) as quantity,
        cast(amount as decimal(12, 2)) as amount,
        _row_hash,
        _load_date,
        _ingested_at
    from (
        {{ latest_by_key(ref('bronze_events'), 'event_id') }}
    )
)

{{ only_new_or_changed('latest', 'event_id') }}

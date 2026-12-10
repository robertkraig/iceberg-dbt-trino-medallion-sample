{#- Lineage columns stamped on every bronze row. All models in one dbt
    invocation share the same _batch_id and _ingested_at. -#}
{% macro ingestion_metadata(source_name) -%}
    cast(from_iso8601_timestamp('{{ run_started_at.isoformat() }}') as timestamp(6) with time zone) as _ingested_at,
    '{{ invocation_id }}' as _batch_id,
    '{{ source_name }}' as _source
{%- endmacro %}

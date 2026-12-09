{#- Bronze ingest for one raw source table (vendor files in s3://raw).

    1. Take deliveries with load_date <= var('load_date') (default: everything).
    2. Hash the business columns (everything except load_date) -> _row_hash.
    3. Keep the first delivery of each distinct hash (drops exact duplicates,
       both within one delivery and across re-sent deliveries).
    4. On incremental runs, skip hashes bronze already holds.

    Result: bronze is append-only and holds every distinct version of a row once. -#}
{% macro bronze_ingest(table_name) -%}
    {%- set raw = source('raw', table_name) -%}
    {%- set cols = [] -%}
    {%- if execute -%}
        {%- for c in adapter.get_columns_in_relation(raw) if c.name | lower != 'load_date' -%}
            {%- do cols.append(c.name | lower) -%}
        {%- endfor -%}
    {%- endif -%}

with delivered as (
    select
        {% for c in cols -%}
        {{ adapter.quote(c) }},
        {% endfor -%}
        cast(load_date as date) as _load_date,
        {{ row_hash(cols) }} as _row_hash,
        "$path"
    from {{ raw }}
    where cast(load_date as date) <= date '{{ var("load_date") }}'
),

first_seen as (
    select *
    from (
        select d.*, row_number() over (partition by _row_hash order by _load_date) as _rn
        from delivered d
    )
    where _rn = 1
)

select
    {% for c in cols -%}
    {{ adapter.quote(c) }},
    {% endfor -%}
    _load_date,
    _row_hash,
    "$path" as _source_file,
    {{ ingestion_metadata('s3://raw/' ~ table_name) }}
from first_seen
{% if is_incremental() -%}
where _row_hash not in (select _row_hash from {{ this }})
{%- endif %}
{%- endmacro %}

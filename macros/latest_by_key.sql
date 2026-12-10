{#- Silver input: the latest version per business key among bronze rows that
    arrived since silver's last load (watermark on _ingested_at). "Latest" is the
    newest delivery (_load_date), then the newest ingestion. -#}
{% macro latest_by_key(relation, key) -%}
    select *
    from (
        select
            b.*,
            row_number() over (
                partition by {{ key }}
                order by _load_date desc, _ingested_at desc
            ) as _rn
        from {{ relation }} b
        {% if is_incremental() -%}
        where _ingested_at > (select coalesce(max(_ingested_at), timestamp '1970-01-01 00:00:00 UTC') from {{ this }})
        {%- endif %}
    )
    where _rn = 1
{%- endmacro %}

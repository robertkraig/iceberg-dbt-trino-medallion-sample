{#- SHA-256 over the given columns, NULL-safe and order-sensitive.
    Two rows hash equal only if every listed column is equal. -#}
{% macro row_hash(columns) -%}
    to_hex(sha256(to_utf8(concat_ws('|'
        {%- for c in columns %},
        coalesce(cast({{ adapter.quote(c) }} as varchar), '<null>')
        {%- endfor %}
    ))))
{%- endmacro %}

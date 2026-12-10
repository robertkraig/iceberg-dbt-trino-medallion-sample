{#- Node names carry their layer as a prefix so they stay unique across the
    project (bronze_orders, silver_orders, gold_*). Strip it for the
    physical table name: silver_orders -> iceberg.silver.orders. -#}
{% macro generate_alias_name(custom_alias_name=none, node=none) -%}
    {%- if custom_alias_name -%}
        {{ custom_alias_name | trim }}
    {%- elif node.version -%}
        {{ node.name ~ "_v" ~ (node.version | replace(".", "_")) }}
    {%- else -%}
        {{ modules.re.sub('^(bronze|silver|gold)_', '', node.name) }}
    {%- endif -%}
{%- endmacro %}

{#- on-run-start: expose every file in s3://raw as a Trino table.

    For each table of source `raw` (models/raw/_sources.yml):
      DROP + CREATE hive.raw.<table>  (external CSV table, all VARCHAR,
                                       partitioned by load_date from the path)
      sync_partition_metadata FULL     (adds new load_date folders, forgets removed ones)

    Dropping an external table never touches the files. Recreating every run keeps
    the definition in step with the YAML. -#}
{% macro register_raw_sources() -%}
    {%- if execute -%}
        {%- set bucket = 's3://raw' -%}
        {%- do run_query("CREATE SCHEMA IF NOT EXISTS hive.raw") -%}
        {%- for node in graph.sources.values() if node.source_name == 'raw' -%}
            {%- set cols = [] -%}
            {%- for c in node.columns.values() -%}
                {%- do cols.append('"' ~ c.name ~ '" varchar') -%}
            {%- endfor -%}
            {%- do run_query("DROP TABLE IF EXISTS hive.raw." ~ node.name) -%}
            {%- do run_query(
                "CREATE TABLE hive.raw." ~ node.name ~ " (" ~ cols | join(', ') ~ ", load_date varchar) "
                ~ "WITH (format = 'CSV', skip_header_line_count = 1, "
                ~ "external_location = '" ~ bucket ~ "/" ~ node.name ~ "', "
                ~ "partitioned_by = ARRAY['load_date'])"
            ) -%}
            {%- do run_query(
                "CALL hive.system.sync_partition_metadata(schema_name => 'raw', table_name => '"
                ~ node.name ~ "', mode => 'FULL')"
            ) -%}
        {%- endfor -%}
    {%- endif -%}
{%- endmacro %}

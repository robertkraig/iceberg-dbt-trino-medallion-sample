{#- Silver MERGE input: keep only keys that are new, or whose row hash differs
    from what silver holds (and is not an older delivery arriving late).
    Unchanged re-deliveries never reach the MERGE, so they cost nothing. -#}
{% macro only_new_or_changed(cte, key) -%}
select s.*
from {{ cte }} s
{% if is_incremental() -%}
left join {{ this }} t
  on s.{{ key }} = t.{{ key }}
where t.{{ key }} is null
   or (s._row_hash <> t._row_hash and s._load_date >= t._load_date)
{%- endif %}
{%- endmacro %}

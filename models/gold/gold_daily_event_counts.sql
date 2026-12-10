-- Event counts by day and type (year/month/day partitions)
select
    event_year,
    event_month,
    event_day,
    event_type,
    count(*) as event_count,
    sum(coalesce(amount, 0)) as total_amount
from {{ ref('silver_events') }}
where event_year = 2026
  and event_month in (1, 2)
group by event_year, event_month, event_day, event_type
order by event_year, event_month, event_day, event_type

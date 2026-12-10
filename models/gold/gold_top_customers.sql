-- Top customers by event revenue
select
    c.customer_id,
    c.customer_name,
    c.region,
    count(*) as purchase_events,
    sum(e.amount) as event_revenue,
    sum(o.total_amount) as order_revenue
from {{ ref('silver_customers') }} c
join {{ ref('silver_events') }} e on c.customer_id = e.customer_id
left join {{ ref('silver_orders') }} o on e.order_id = o.order_id
where e.event_type = 'PURCHASE' and e.event_year = 2026
group by c.customer_id, c.customer_name, c.region
order by event_revenue desc

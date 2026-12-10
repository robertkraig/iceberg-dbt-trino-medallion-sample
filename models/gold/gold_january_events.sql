-- January events joined to customers/products
select
    e.event_date,
    e.event_id,
    c.customer_name,
    e.event_type,
    p.product_name,
    e.quantity,
    e.amount
from {{ ref('silver_events') }} e
join {{ ref('silver_customers') }} c
  on e.customer_id = c.customer_id
left join {{ ref('silver_products') }} p
  on e.product_id = p.product_id
where e.event_year = 2026
  and e.event_month = 1
order by e.event_date, e.event_id

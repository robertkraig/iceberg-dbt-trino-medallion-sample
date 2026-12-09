-- Purchase events joined to orders, items, customers, products
select
    e.event_date,
    e.event_year,
    e.event_month,
    e.event_day,
    e.order_id,
    c.customer_name,
    c.region,
    p.product_name,
    oi.qty,
    oi.unit_price,
    e.quantity as event_qty,
    e.amount as event_amount,
    (oi.qty * oi.unit_price) as order_line_total,
    o.status
from {{ ref('silver_events') }} e
join {{ ref('silver_orders') }} o
  on e.order_id = o.order_id
 and e.customer_id = o.customer_id
 and e.event_date = o.order_date
join {{ ref('silver_customers') }} c
  on e.customer_id = c.customer_id
join {{ ref('silver_order_items') }} oi
  on e.order_id = oi.order_id
 and e.event_date = oi.order_date
 and e.product_id = oi.product_id
join {{ ref('silver_products') }} p
  on e.product_id = p.product_id
where e.event_type = 'PURCHASE'
  and e.event_year = 2026
  and e.event_month in (1, 2)
order by e.event_date, e.order_id, p.product_name

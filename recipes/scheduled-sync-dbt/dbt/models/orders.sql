select id, change_id, amount
from {{ source('orders_feed', 'orders') }}

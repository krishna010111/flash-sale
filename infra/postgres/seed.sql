-- 1M users, 1,000 products and their stock, generated INSIDE Postgres (no file, no network).
--
-- Password for every seeded user: loadtest123!
-- bcrypt is computed ONCE per cost in the CTE and reused: hashing per row would mean a million
-- bcrypt calls, which takes hours.
--   users 1..10,000   cost 10: slow, realistic. Simulation 4 logs in as these.
--   everyone else     cost 6:  cheap, so the other tests aren't CPU-bound on login.
WITH h AS (
  SELECT crypt('loadtest123!', gen_salt('bf', 10)) AS slow,
         crypt('loadtest123!', gen_salt('bf', 6))  AS fast
)
INSERT INTO users (email, pw_hash, name, tenant)
SELECT 'user' || g || '@load.test',
       CASE WHEN g <= 10000 THEN h.slow ELSE h.fast END,
       'Load User ' || g,
       CASE WHEN g % 2 = 0 THEN 'retail' ELSE 'wholesale' END
FROM generate_series(1, 1000000) AS g, h;

INSERT INTO products (sku, name, price_cents)
SELECT 'SKU-' || g,
       CASE WHEN g = 1 THEN 'Flash deal: noise-cancelling headphones' ELSE 'Product ' || g END,
       CASE WHEN g = 1 THEN 99900 ELSE 1000 + (g % 9000) END
FROM generate_series(1, 1000) AS g;

-- Product 1 is the flash-sale item: only 100 units, for the oversell simulation.
INSERT INTO inventory (product_id, stock)
SELECT id, CASE WHEN id = 1 THEN 100 ELSE 10000 END FROM products;

ANALYZE;

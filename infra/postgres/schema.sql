-- Flash-sale schema. Loaded by the data box at boot (infra/20-platform/data-box.sh.tftpl).
--
-- users.email deliberately has NO index: simulation 2 shows the sequential scan, then adds
--   CREATE UNIQUE INDEX CONCURRENTLY idx_users_email ON users(email);
CREATE EXTENSION IF NOT EXISTS pgcrypto;

CREATE TABLE users (
  id          BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  email       TEXT NOT NULL,                 -- no UNIQUE yet: simulation 2 adds it
  pw_hash     TEXT NOT NULL,                 -- bcrypt ($2a$), or '!' for Cognito-only users
  name        TEXT,
  tenant      TEXT NOT NULL DEFAULT 'retail',
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE products (
  id          BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  sku         TEXT UNIQUE NOT NULL,
  name        TEXT NOT NULL,
  price_cents INT NOT NULL
);

CREATE TABLE inventory (
  product_id BIGINT PRIMARY KEY REFERENCES products(id),
  stock      INT NOT NULL CHECK (stock >= 0)
);

CREATE TABLE orders (
  id          BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  user_id     BIGINT NOT NULL REFERENCES users(id),
  product_id  BIGINT NOT NULL REFERENCES products(id),
  qty         INT NOT NULL CHECK (qty > 0),
  status      TEXT NOT NULL DEFAULT 'CONFIRMED',   -- CONFIRMED -> BILLED (billing-worker)
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_orders_user ON orders(user_id);

-- Written by analytics-worker from the Kafka topic order-events.
CREATE TABLE sales_by_product (
  product_id  BIGINT PRIMARY KEY REFERENCES products(id),
  units       BIGINT NOT NULL DEFAULT 0,
  updated_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- The application's own login. Not a superuser, on purpose:
--   least privilege  it can read and write rows, but can't create indexes, drop tables or read
--                    other databases. Schema changes (like simulation 2's index) stay with the DBA.
--   simulation 3     Postgres keeps superuser_reserved_connections (3) slots that only superusers
--                    may use. With max_connections=50 the app gets 47, which is the budget the
--                    simulation's arithmetic is built on.
-- Run with: psql -v shop_password=... -f schema.sql
CREATE ROLE shop LOGIN PASSWORD :'shop_password';
GRANT SELECT, INSERT, UPDATE ON ALL TABLES IN SCHEMA public TO shop;
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA public TO shop;

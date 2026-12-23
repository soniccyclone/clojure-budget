-- The whole schema, applied idempotently at boot by src/db.lisp.
-- Five tables, no triggers, no cache, SQLite dialect. Every CREATE
-- carries IF NOT EXISTS so booting twice is booting once.
-- Dates are ISO-8601 TEXT (SQLite's date functions compare and sort
-- them correctly, which is all a ledger needs); booleans are INTEGER
-- 0/1; money is integer cents, always.

PRAGMA foreign_keys = ON;   -- per-connection; also set in db.lisp, shown here for honesty

CREATE TABLE IF NOT EXISTS users (
  id            INTEGER PRIMARY KEY AUTOINCREMENT,
  name          TEXT UNIQUE NOT NULL,
  pw_hash       TEXT NOT NULL,            -- PBKDF2-SHA256, salted. Not "text". A hash.
  default_budget_id INTEGER REFERENCES budgets(id),
  surplus_budget_id INTEGER REFERENCES budgets(id)
);

CREATE TABLE IF NOT EXISTS budgets (
  id            INTEGER PRIMARY KEY AUTOINCREMENT,
  user_id       INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  name          TEXT NOT NULL,
  amount_cents  INTEGER NOT NULL,         -- per-paycheck allocation target
  timeframe     TEXT NOT NULL CHECK (timeframe IN ('weekly','biweekly','monthly','yearly')),
  default_description TEXT,               -- p.5: the "Gas" budget always enters "Gas"
  deleted_at    TEXT                      -- p.7: deleted budgets end here; history retained
);

CREATE TABLE IF NOT EXISTS income_sources (
  id            INTEGER PRIMARY KEY AUTOINCREMENT,
  user_id       INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  name          TEXT NOT NULL,
  amount_cents  INTEGER NOT NULL,
  timeframe     TEXT NOT NULL CHECK (timeframe IN ('weekly','biweekly','monthly'))
);

CREATE TABLE IF NOT EXISTS paydays (
  id              INTEGER PRIMARY KEY AUTOINCREMENT,
  user_id         INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  income_source_id INTEGER NOT NULL REFERENCES income_sources(id),
  payday_date     TEXT NOT NULL DEFAULT (date('now')),
  note            TEXT
);

CREATE TABLE IF NOT EXISTS transactions (
  id            INTEGER PRIMARY KEY AUTOINCREMENT,
  budget_id     INTEGER NOT NULL REFERENCES budgets(id),
  amount_cents  INTEGER NOT NULL,         -- expenses negative, credits positive. Signed, always.
  tx_date       TEXT NOT NULL DEFAULT (date('now')),
  description   TEXT NOT NULL DEFAULT '',
  automated     INTEGER NOT NULL DEFAULT 0,
  payday_id     INTEGER REFERENCES paydays(id) ON DELETE SET NULL
);

CREATE INDEX IF NOT EXISTS idx_transactions_budget_date ON transactions (budget_id, tx_date);

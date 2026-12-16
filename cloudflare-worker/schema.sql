-- 净帧 AI 视频工坊 D1 Schema v2 (iOS + Web 统一 SaaS)

CREATE TABLE IF NOT EXISTS users (
  user_id TEXT PRIMARY KEY,
  device_id TEXT UNIQUE NOT NULL,
  apple_sub TEXT UNIQUE,
  email TEXT,
  display_name TEXT,
  app_account_token TEXT UNIQUE,
  credits_balance INTEGER NOT NULL DEFAULT 0,
  is_pro INTEGER NOT NULL DEFAULT 0,
  subscription_tier TEXT,
  subscription_expires_at TEXT,
  trial_granted INTEGER NOT NULL DEFAULT 0,
  created_at TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS jobs (
  id TEXT PRIMARY KEY,
  user_id TEXT NOT NULL,
  tool_id TEXT NOT NULL DEFAULT 'erase_watermark',
  pipeline_step INTEGER NOT NULL DEFAULT 1,
  options_json TEXT,
  object_key TEXT NOT NULL,
  mediakit_task_id TEXT,
  status TEXT NOT NULL,
  stage_message TEXT NOT NULL,
  progress REAL NOT NULL DEFAULT 0.0,
  start_sec REAL NOT NULL,
  end_sec REAL NOT NULL,
  target TEXT NOT NULL,
  credits_charged INTEGER NOT NULL DEFAULT 0,
  credits_refunded INTEGER NOT NULL DEFAULT 0,
  credits_settled INTEGER NOT NULL DEFAULT 0,
  result_url TEXT,
  error_message TEXT,
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_jobs_user_created ON jobs (user_id, created_at);
CREATE INDEX IF NOT EXISTS idx_jobs_status_updated ON jobs (status, updated_at);

CREATE TABLE IF NOT EXISTS credit_ledger (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  user_id TEXT NOT NULL,
  delta INTEGER NOT NULL,
  reason TEXT NOT NULL,
  ref_id TEXT NOT NULL,
  created_at TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS iap_transactions (
  transaction_id TEXT PRIMARY KEY,
  user_id TEXT NOT NULL,
  product_id TEXT NOT NULL,
  credits_granted INTEGER NOT NULL,
  status TEXT NOT NULL,
  channel TEXT NOT NULL DEFAULT 'apple_iap',
  amount_usd REAL NOT NULL DEFAULT 0.0,
  created_at TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS daily_usage (
  day TEXT PRIMARY KEY,
  jobs_count INTEGER NOT NULL DEFAULT 0,
  total_billable_seconds INTEGER NOT NULL DEFAULT 0
);

CREATE TABLE IF NOT EXISTS app_settings (
  key TEXT PRIMARY KEY,
  value TEXT NOT NULL,
  updated_at TEXT NOT NULL
);

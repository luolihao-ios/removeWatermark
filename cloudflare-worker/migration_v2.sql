-- Incremental migration from v1 D1 schema to v2 (run once on existing remote D1)
ALTER TABLE users ADD COLUMN apple_sub TEXT;
ALTER TABLE users ADD COLUMN email TEXT;
ALTER TABLE users ADD COLUMN display_name TEXT;
CREATE UNIQUE INDEX IF NOT EXISTS idx_users_apple_sub ON users (apple_sub) WHERE apple_sub IS NOT NULL;

ALTER TABLE jobs ADD COLUMN tool_id TEXT NOT NULL DEFAULT 'erase_watermark';
ALTER TABLE jobs ADD COLUMN pipeline_step INTEGER NOT NULL DEFAULT 1;
ALTER TABLE jobs ADD COLUMN options_json TEXT;
CREATE INDEX IF NOT EXISTS idx_jobs_status_updated ON jobs (status, updated_at);

ALTER TABLE iap_transactions ADD COLUMN channel TEXT NOT NULL DEFAULT 'apple_iap';
ALTER TABLE iap_transactions ADD COLUMN amount_usd REAL NOT NULL DEFAULT 0.0;

CREATE TABLE IF NOT EXISTS app_settings (
  key TEXT PRIMARY KEY,
  value TEXT NOT NULL,
  updated_at TEXT NOT NULL
);

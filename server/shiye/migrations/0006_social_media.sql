-- 上游社媒解析结果短期缓存：防止多模态或分析重试时重复调用付费接口
CREATE TABLE IF NOT EXISTS social_fetch_cache (
  provider text NOT NULL,
  platform text NOT NULL,
  canonical_key text NOT NULL,
  payload jsonb NOT NULL,
  schema_version int NOT NULL DEFAULT 1,
  fetched_at timestamptz NOT NULL DEFAULT now(),
  expires_at timestamptz NOT NULL,
  PRIMARY KEY (provider, platform, canonical_key)
);
CREATE INDEX IF NOT EXISTS social_fetch_cache_expires
  ON social_fetch_cache (expires_at);

-- 每日原子配额表：防止多 worker 并发穿透预算上限
CREATE TABLE IF NOT EXISTS external_fetch_quota (
  provider text NOT NULL,
  quota_date date NOT NULL,
  used_calls int NOT NULL DEFAULT 0,
  PRIMARY KEY (provider, quota_date)
);

-- 外部解析调用审计日志（不记录密钥与完整正文）
CREATE TABLE IF NOT EXISTS external_fetch_usage (
  id bigserial PRIMARY KEY,
  job_id uuid,
  item_id uuid,
  provider text NOT NULL,
  platform text NOT NULL,
  endpoint text NOT NULL,
  cache_hit bool NOT NULL DEFAULT false,
  ok bool NOT NULL DEFAULT false,
  error_code text,
  latency_ms int,
  at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS external_fetch_usage_at
  ON external_fetch_usage (provider, at DESC);

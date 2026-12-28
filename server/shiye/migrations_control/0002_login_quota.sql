-- 邮箱登录、邀请码、等级和全站记账。不存任何收录内容。
CREATE TABLE plans (
  name text PRIMARY KEY,
  label text NOT NULL,
  daily_model_calls int NOT NULL,
  monthly_cost_usd numeric(12,4) NOT NULL,  -- 不对用户显示
  daily_social_calls int NOT NULL,
  monthly_transcribe_minutes int NOT NULL,
  storage_bytes bigint NOT NULL
);
INSERT INTO plans VALUES
  ('trial',    '体验', 100,  0.3, 5,  60,   1073741824),
  ('standard', '标准', 300,  1,   20, 300,  5368709120),
  ('premium',  '高级', 1000, 3,   60, 1200, 21474836480);

ALTER TABLE users ADD COLUMN email text UNIQUE;
ALTER TABLE users ADD COLUMN plan text NOT NULL DEFAULT 'trial' REFERENCES plans(name);

CREATE TABLE invites (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  code_hash text NOT NULL UNIQUE,
  plan text NOT NULL REFERENCES plans(name),
  email text,
  created_at timestamptz NOT NULL DEFAULT now(),
  expires_at timestamptz,
  used_by uuid REFERENCES users(id),
  used_at timestamptz,
  revoked_at timestamptz
);

-- email_key、key 都是带服务端密钥的 HMAC，库里没有验证码和收件人明文
CREATE TABLE email_codes (
  email_key text PRIMARY KEY,
  code_mac text NOT NULL,
  attempts int NOT NULL DEFAULT 0,
  expires_at timestamptz NOT NULL
);
CREATE TABLE auth_events (kind text NOT NULL, key text NOT NULL, at timestamptz NOT NULL);
CREATE INDEX auth_events_lookup ON auth_events (kind, key, at);

CREATE TABLE usage (
  id bigserial PRIMARY KEY,
  user_id uuid,  -- 空表示运营者的连通性检查
  at timestamptz NOT NULL,
  purpose text NOT NULL,
  model text NOT NULL,
  cost numeric(14,8) NOT NULL,
  seconds double precision
);
CREATE INDEX usage_at ON usage (at);
CREATE INDEX usage_user_at ON usage (user_id, at);

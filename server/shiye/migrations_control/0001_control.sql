-- 多用户模式的全站信息，不存任何收录内容。
CREATE TABLE users (
  id uuid PRIMARY KEY,
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active','disabled')),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE pairing_codes (
  code_hash text PRIMARY KEY,
  user_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  expires_at timestamptz NOT NULL
);
CREATE TABLE meta (key text PRIMARY KEY, value text NOT NULL);
INSERT INTO meta VALUES ('server_id', gen_random_uuid()::text);
CREATE TABLE worker_heartbeat (worker_id text PRIMARY KEY, seen_at timestamptz NOT NULL);

CREATE TABLE meta (key text PRIMARY KEY, value text NOT NULL);
INSERT INTO meta VALUES ('server_id', gen_random_uuid()::text), ('epoch', substr(md5(random()::text), 1, 8));

CREATE TABLE settings (
  id int PRIMARY KEY DEFAULT 1 CHECK (id = 1),
  entity_id uuid NOT NULL DEFAULT '00000000-0000-4000-8000-000000000001',
  version int NOT NULL DEFAULT 1,
  timezone text NOT NULL DEFAULT 'Asia/Taipei',
  review_enabled bool NOT NULL DEFAULT true,
  review_max_cards int NOT NULL DEFAULT 3,
  relations_enabled bool NOT NULL DEFAULT true,
  ai_enabled bool NOT NULL DEFAULT true,
  personal_context text NOT NULL DEFAULT '',
  updated_at timestamptz NOT NULL DEFAULT now()
);
INSERT INTO settings (id) VALUES (1);

CREATE TABLE devices (
  id uuid PRIMARY KEY,
  name text NOT NULL,
  platform text NOT NULL,
  app_version text,
  timezone text NOT NULL,
  token_hash text NOT NULL UNIQUE,
  is_primary_reminder bool NOT NULL DEFAULT false,
  notification_permission text NOT NULL DEFAULT 'unknown',
  paired_at timestamptz NOT NULL DEFAULT now(),
  last_seen_at timestamptz NOT NULL DEFAULT now(),
  revoked_at timestamptz
);
CREATE TABLE pairing_codes (
  code_hash text PRIMARY KEY,
  expires_at timestamptz NOT NULL,
  claimed_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE idempotency (
  device_id uuid NOT NULL REFERENCES devices(id) ON DELETE CASCADE,
  key uuid NOT NULL,
  request_hash text NOT NULL,
  status int NOT NULL,
  body jsonb,
  item_id uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (device_id, key)
);
CREATE INDEX idempotency_item ON idempotency (item_id);
CREATE INDEX idempotency_created ON idempotency (created_at);

CREATE TABLE items (
  id uuid PRIMARY KEY,
  version int NOT NULL DEFAULT 1,
  field_versions jsonb NOT NULL DEFAULT '{}',
  type text NOT NULL CHECK (type IN ('article','idea','task','note')),
  type_source text NOT NULL DEFAULT 'auto',
  title text NOT NULL DEFAULT '',
  title_source text NOT NULL DEFAULT 'auto',
  raw_text text NOT NULL DEFAULT '',
  body_text text NOT NULL DEFAULT '',
  body_edited bool NOT NULL DEFAULT false,
  note text NOT NULL DEFAULT '',
  capture_notes jsonb NOT NULL DEFAULT '[]',
  capture_mode text NOT NULL DEFAULT 'save_only',
  source_kind text NOT NULL,
  url text, canonical_url text, site_name text, author text, published_at timestamptz,
  archived bool NOT NULL DEFAULT false, archived_at timestamptz,
  bookmarked bool NOT NULL DEFAULT false,
  read_paragraph_id text,
  processing jsonb NOT NULL DEFAULT '{"stage":null,"state":"idle","attempts":0,"next_retry_at":null,"error":null}',
  extraction jsonb NOT NULL DEFAULT '{"state":"not_applicable","coverage":"none","snapshot_id":null,"manual":false,"message":null,"error_code":null}',
  analysis jsonb,
  transcription jsonb,
  task jsonb,
  active_skill text,
  captured_at timestamptz NOT NULL,
  timezone text NOT NULL,
  created_by_device_id uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  deleted_at timestamptz, purge_at timestamptz
);
CREATE INDEX items_captured ON items (captured_at DESC, id DESC) WHERE deleted_at IS NULL;
CREATE INDEX items_url ON items (canonical_url) WHERE deleted_at IS NULL;
CREATE INDEX items_purge ON items (purge_at) WHERE purge_at IS NOT NULL;

CREATE TABLE item_conflicts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  item_id uuid NOT NULL REFERENCES items(id) ON DELETE CASCADE,
  operation_id uuid NOT NULL,
  field text NOT NULL, text text NOT NULL, base_version int NOT NULL,
  device_id uuid, created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (item_id, operation_id, field)
);
CREATE TABLE attachments (
  id uuid PRIMARY KEY,
  item_id uuid NOT NULL REFERENCES items(id) ON DELETE CASCADE,
  kind text NOT NULL, filename text NOT NULL, mime_type text NOT NULL,
  byte_size bigint NOT NULL, sha256 text NOT NULL, duration_ms int,
  uploaded_bytes bigint NOT NULL DEFAULT 0,
  state text NOT NULL DEFAULT 'pending',
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX attachments_item ON attachments (item_id);
CREATE TABLE snapshots (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  item_id uuid NOT NULL REFERENCES items(id) ON DELETE CASCADE,
  title text, author text, site_name text, url text,
  coverage text NOT NULL, coverage_note text, manual bool NOT NULL DEFAULT false,
  fetched_at timestamptz NOT NULL DEFAULT now(),
  content_hash text NOT NULL,
  paragraphs jsonb NOT NULL
);
CREATE INDEX snapshots_item ON snapshots (item_id);
CREATE TABLE messages (
  id uuid PRIMARY KEY,
  item_id uuid NOT NULL REFERENCES items(id) ON DELETE CASCADE,
  seq int NOT NULL,
  role text NOT NULL, kind text NOT NULL DEFAULT 'text', skill_id text,
  text text NOT NULL DEFAULT '', status text NOT NULL,
  error jsonb, reply_to uuid, selection jsonb,
  citations jsonb NOT NULL DEFAULT '[]', structured jsonb, model jsonb,
  created_at timestamptz NOT NULL DEFAULT now(), updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (item_id, seq)
);
CREATE TABLE reminders (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  item_id uuid NOT NULL UNIQUE REFERENCES items(id) ON DELETE CASCADE,
  version int NOT NULL, plan_version int NOT NULL,
  status text NOT NULL, remind_at timestamptz NOT NULL, timezone text NOT NULL,
  confirmed_at timestamptz NOT NULL, due_at timestamptz, missed bool NOT NULL DEFAULT false,
  history jsonb NOT NULL DEFAULT '[]',
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX reminders_due ON reminders (remind_at) WHERE status = 'scheduled';
CREATE TABLE reminder_deliveries (
  reminder_id uuid NOT NULL REFERENCES reminders(id) ON DELETE CASCADE,
  device_id uuid NOT NULL REFERENCES devices(id) ON DELETE CASCADE,
  plan_version int NOT NULL, state text NOT NULL, detail text, occurred_at timestamptz NOT NULL,
  PRIMARY KEY (reminder_id, device_id)
);

CREATE SEQUENCE change_seq;
-- 每个实体一行，只保留最新变更。分配 seq 前持有咨询锁，保证提交顺序与 seq 一致。
CREATE TABLE changes (
  entity_type text NOT NULL, entity_id uuid NOT NULL,
  seq bigint NOT NULL UNIQUE, op text NOT NULL, version int NOT NULL DEFAULT 0,
  merged_into uuid, changed_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (entity_type, entity_id)
);
INSERT INTO changes (entity_type, entity_id, seq, op, version)
  SELECT 'settings', entity_id, nextval('change_seq'), 'upsert', 1 FROM settings;

CREATE TABLE jobs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  kind text NOT NULL, item_id uuid, entity_id uuid, payload jsonb NOT NULL DEFAULT '{}',
  state text NOT NULL DEFAULT 'queued',
  attempts int NOT NULL DEFAULT 0, max_attempts int NOT NULL DEFAULT 3,
  run_at timestamptz NOT NULL DEFAULT now(),
  lease_until timestamptz, worker_id text, error jsonb,
  created_at timestamptz NOT NULL DEFAULT now(), finished_at timestamptz
);
CREATE INDEX jobs_ready ON jobs (run_at) WHERE state IN ('queued','running');
CREATE INDEX jobs_item ON jobs (item_id);
CREATE TABLE worker_heartbeat (worker_id text PRIMARY KEY, seen_at timestamptz NOT NULL);

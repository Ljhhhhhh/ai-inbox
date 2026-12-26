SELECT pg_advisory_xact_lock(7418003);

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_attribute
    WHERE attrelid = 'items'::regclass AND attname = 'transcript_revision' AND NOT attisdropped
  ) THEN
    ALTER TABLE items ADD COLUMN transcript_revision int NOT NULL DEFAULT 0;
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_attribute
    WHERE attrelid = 'items'::regclass AND attname = 'supplements' AND NOT attisdropped
  ) THEN
    ALTER TABLE items ADD COLUMN supplements jsonb NOT NULL DEFAULT '[]'::jsonb;
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_attribute
    WHERE attrelid = 'items'::regclass AND attname = 'capture_context_item_id' AND NOT attisdropped
  ) THEN
    ALTER TABLE items ADD COLUMN capture_context_item_id uuid;
  END IF;
END $$;

CREATE TABLE IF NOT EXISTS voice_proposals (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  source_item_id uuid NOT NULL REFERENCES items(id) ON DELETE CASCADE,
  source_revision int NOT NULL DEFAULT 0,
  action_index int NOT NULL DEFAULT 0,
  revision int NOT NULL DEFAULT 1,
  action text NOT NULL CHECK (action IN (
    'select_target', 'reschedule', 'confirm_reminder', 'cancel_reminder',
    'append_note', 'complete', 'pause', 'drop', 'reopen'
  )),
  status text NOT NULL DEFAULT 'pending' CHECK (status IN (
    'pending', 'applied', 'rejected', 'invalidated'
  )),
  target_item_id uuid REFERENCES items(id) ON DELETE SET NULL,
  candidate_targets jsonb NOT NULL DEFAULT '[]'::jsonb,
  excerpt text NOT NULL DEFAULT '',
  before_state jsonb,
  after_state jsonb,
  target_version int,
  reminder_version int,
  needs_time_input bool NOT NULL DEFAULT false,
  reason text,
  applied_operation_id uuid,
  resolved_at timestamptz,
  resolved_by_device_id uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (source_item_id, source_revision, action_index)
);

CREATE INDEX IF NOT EXISTS voice_proposals_source ON voice_proposals (source_item_id);
CREATE INDEX IF NOT EXISTS voice_proposals_target ON voice_proposals (target_item_id) WHERE target_item_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS voice_proposals_pending ON voice_proposals (status, created_at DESC) WHERE status = 'pending';

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_attribute
    WHERE attrelid = 'voice_proposals'::regclass AND attname = 'revision' AND NOT attisdropped
  ) THEN
    ALTER TABLE voice_proposals ADD COLUMN revision int NOT NULL DEFAULT 1;
  END IF;
END $$;

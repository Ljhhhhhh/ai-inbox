ALTER TABLE attachments ADD COLUMN IF NOT EXISTS message_id uuid REFERENCES messages(id) ON DELETE CASCADE;
ALTER TABLE attachments ADD COLUMN IF NOT EXISTS extracted_text text;
ALTER TABLE attachments ADD COLUMN IF NOT EXISTS extract_state text NOT NULL DEFAULT 'not_applicable';
ALTER TABLE attachments ADD COLUMN IF NOT EXISTS extract_error jsonb;
CREATE INDEX IF NOT EXISTS attachments_message ON attachments (message_id) WHERE message_id IS NOT NULL;

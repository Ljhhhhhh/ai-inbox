SELECT pg_advisory_xact_lock(7418002);

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_attribute WHERE attrelid = 'items'::regclass AND attname = 'read' AND NOT attisdropped) THEN
    RETURN;
  END IF;

  -- 先让已有条目为已读，再把新条目的默认值改为未读。
  ALTER TABLE items ADD COLUMN read bool NOT NULL DEFAULT true;
  ALTER TABLE items ALTER COLUMN read SET DEFAULT false;

  -- 让已同步的设备也收到新字段，保留条目版本与删除墓碑。
  UPDATE changes SET seq = nextval('change_seq'), changed_at = now()
  WHERE entity_type = 'item' AND op = 'upsert';

  -- 补齐旧操作回执中的条目快照，让重放也符合新契约。
  UPDATE idempotency SET body = body || '{"read":true}'::jsonb
  WHERE body ? 'read_paragraph_id' AND NOT (body ? 'read');
  UPDATE idempotency SET body = jsonb_set(body, '{item,read}', 'true'::jsonb)
  WHERE (body->'item') ? 'read_paragraph_id' AND NOT ((body->'item') ? 'read');
  UPDATE idempotency SET body = jsonb_set(body, '{error,details,current,read}', 'true'::jsonb)
  WHERE (body#>'{error,details,current}') ? 'read_paragraph_id'
    AND NOT ((body#>'{error,details,current}') ? 'read');
END $$;

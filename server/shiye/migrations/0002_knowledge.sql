CREATE TABLE chunks (
  id bigserial PRIMARY KEY,
  item_id uuid NOT NULL REFERENCES items(id) ON DELETE CASCADE,
  field text NOT NULL, snapshot_id uuid, paragraph_id text, section_index int, message_id uuid,
  text text NOT NULL, tsv tsvector NOT NULL,
  embedding bytea, embedding_model text
);
CREATE INDEX chunks_item ON chunks (item_id);
CREATE INDEX chunks_tsv ON chunks USING gin (tsv);

CREATE TABLE questions (
  id uuid PRIMARY KEY, question text NOT NULL, item_ids uuid[], include_knowledge bool NOT NULL DEFAULT false,
  timezone text NOT NULL, status text NOT NULL, grounded bool, answer text,
  points jsonb NOT NULL DEFAULT '[]', gap text, citations jsonb NOT NULL DEFAULT '[]',
  read_scope jsonb, error jsonb, model jsonb, read_item_ids uuid[] NOT NULL DEFAULT '{}',
  created_at timestamptz NOT NULL DEFAULT now(), deleted_at timestamptz
);
CREATE TABLE review_cards (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  day date NOT NULL, kind text NOT NULL, dedupe_key text NOT NULL UNIQUE,
  item_ids uuid[] NOT NULL, reason text NOT NULL, insight text, refs jsonb NOT NULL,
  status text NOT NULL DEFAULT 'open', snoozed_until timestamptz,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE knowledge_drafts (
  id uuid PRIMARY KEY, version int NOT NULL DEFAULT 1, status text NOT NULL DEFAULT 'draft',
  title text NOT NULL, text text NOT NULL, targets text[] NOT NULL,
  sources jsonb NOT NULL, source_item_ids uuid[] NOT NULL,
  writes jsonb NOT NULL, confirmed_hashes jsonb NOT NULL DEFAULT '{}', file_hashes jsonb NOT NULL DEFAULT '{}',
  created_at timestamptz NOT NULL DEFAULT now(), updated_at timestamptz NOT NULL DEFAULT now()
);

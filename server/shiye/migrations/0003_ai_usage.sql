CREATE TABLE ai_usage (
  id bigserial PRIMARY KEY, at timestamptz NOT NULL DEFAULT now(), job_id uuid, purpose text NOT NULL,
  provider text NOT NULL, model text NOT NULL, prompt_version text NOT NULL, ok bool, error_code text,
  latency_ms int, input_tokens int, output_tokens int
);
CREATE INDEX ai_usage_at ON ai_usage (at);

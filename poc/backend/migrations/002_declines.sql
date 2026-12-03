CREATE TABLE IF NOT EXISTS request_declines (
  request_id uuid NOT NULL REFERENCES requests(id) ON DELETE CASCADE,
  helper_id uuid NOT NULL REFERENCES devices(id),
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (request_id, helper_id)
);

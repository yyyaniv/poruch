ALTER TABLE requests
  DROP CONSTRAINT requests_state_check,
  ADD CONSTRAINT requests_state_check CHECK (state IN ('pending','accepted','cancelled','expired','declined'));

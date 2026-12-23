--- migration:up
-- Store links to original facts once per fork. No body or step is copied.
-- A later completion of a previously pending step is outside the snapshot.
CREATE TABLE agent_fork_sources (
  organization text NOT NULL,
  fork_id uuid NOT NULL,
  history_position bigint NOT NULL,
  source_session_id uuid NOT NULL,
  source_sequence bigint NOT NULL,
  source_run_id uuid NOT NULL,
  source_finished boolean NOT NULL,
  PRIMARY KEY (organization, fork_id, history_position),
  FOREIGN KEY (organization, fork_id) REFERENCES agent_sessions (organization, id),
  FOREIGN KEY (organization, source_session_id, source_sequence, source_run_id)
    REFERENCES agent_steps (organization, session_id, sequence, run_id),
  CHECK (fork_id <> source_session_id)
);
CREATE TRIGGER agent_preserve_fork_sources
  BEFORE UPDATE OR DELETE OR TRUNCATE ON agent_fork_sources
  FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();

ALTER TABLE agent_fork_sources ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_fork_sources FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_fork_sources
  USING (
    organization = NULLIF(current_setting('dream_agent.organization', true), '')
    OR (current_user = 'agent_runtime' AND current_setting('dream_agent.scope', true) = 'runtime')
  );

ALTER TABLE agent_sessions ADD CONSTRAINT agent_fork_identity CHECK (
  (forked_from IS NULL) = (forked_at_sequence IS NULL) AND id IS DISTINCT FROM forked_from
);
CREATE TRIGGER agent_preserve_fork_cut
  BEFORE UPDATE OF forked_from, forked_at_sequence ON agent_sessions
  FOR EACH ROW WHEN (OLD.forked_from IS DISTINCT FROM NEW.forked_from
                  OR OLD.forked_at_sequence IS DISTINCT FROM NEW.forked_at_sequence)
  EXECUTE FUNCTION agent_preserve_fact();

-- The trusted adapter supplies current run access for this audience.
-- Denied positions remain gaps, so a cut never changes its meaning when
-- permissions change. Authorization of referenced content is separate.
CREATE FUNCTION agent_load_history(tenant text, session_key uuid, readable_runs uuid[])
RETURNS TABLE (
  history_position bigint, source_session_id uuid, source_sequence bigint, source_run_id uuid,
  kind text, state text, definition_version text, call_id text, workflow_key text,
  payload_ref uuid, result_ref uuid, started_at timestamptz, finished_at timestamptz
) LANGUAGE sql STABLE AS $body$
  SELECT coalesce(s.forked_at_sequence, 0) + j.sequence, j.session_id, j.sequence,
    j.run_id, j.kind, j.state, j.definition_version, j.call_id, j.workflow_key,
    j.payload_ref, j.result_ref, j.started_at, j.finished_at
  FROM agent_sessions s
  JOIN agent_steps j ON j.organization = s.organization AND j.session_id = s.id
  WHERE s.organization = tenant AND s.id = session_key AND j.run_id = ANY(readable_runs)
  UNION ALL
  SELECT f.history_position, j.session_id, j.sequence, j.run_id, j.kind,
    CASE WHEN f.source_finished THEN j.state ELSE 'started' END,
    j.definition_version, j.call_id, j.workflow_key, j.payload_ref,
    CASE WHEN f.source_finished THEN j.result_ref END,
    j.started_at, CASE WHEN f.source_finished THEN j.finished_at END
  FROM agent_fork_sources f
  JOIN agent_steps j ON j.organization = f.organization AND j.session_id = f.source_session_id
    AND j.sequence = f.source_sequence AND j.run_id = f.source_run_id
  WHERE f.organization = tenant AND f.fork_id = session_key AND f.source_run_id = ANY(readable_runs)
  ORDER BY 1
$body$;

CREATE FUNCTION agent_fork_session(
  tenant text, source_id uuid, cut bigint, destination_id uuid, creator text, readable_runs uuid[]
) RETURNS uuid LANGUAGE plpgsql AS $body$
DECLARE
  ordering text;
BEGIN
  SELECT input_order INTO ordering FROM agent_sessions
    WHERE organization = tenant AND id = source_id FOR SHARE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'History position unavailable' USING ERRCODE = 'no_data_found';
  END IF;

  INSERT INTO agent_sessions (id, organization, created_by, input_order, forked_from, forked_at_sequence)
    VALUES (destination_id, tenant, creator, ordering, source_id, cut);
  INSERT INTO agent_fork_sources
    (organization, fork_id, history_position, source_session_id, source_sequence, source_run_id, source_finished)
    SELECT tenant, destination_id, h.history_position, h.source_session_id, h.source_sequence,
           h.source_run_id, h.state = 'finished'
    FROM agent_load_history(tenant, source_id, readable_runs) h WHERE h.history_position <= cut;
  IF NOT EXISTS (SELECT FROM agent_fork_sources
                 WHERE organization = tenant AND fork_id = destination_id AND history_position = cut) THEN
    RAISE EXCEPTION 'History position unavailable' USING ERRCODE = 'no_data_found';
  END IF;
  RETURN destination_id;
END
$body$;

UPDATE agent_schema_version SET version = 6;

--- migration:down
DROP FUNCTION agent_fork_session(text, uuid, bigint, uuid, text, uuid[]);
DROP FUNCTION agent_load_history(text, uuid, uuid[]);
DROP TRIGGER agent_preserve_fork_cut ON agent_sessions;
ALTER TABLE agent_sessions DROP CONSTRAINT agent_fork_identity;
DROP TABLE agent_fork_sources;
UPDATE agent_schema_version SET version = 5;

--- migration:end

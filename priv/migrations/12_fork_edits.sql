--- migration:up
-- The body is removable. Keep its author and source link as durable facts.
ALTER TABLE agent_audit ADD CONSTRAINT agent_audit_tenant_key UNIQUE (organization, id);
CREATE TABLE agent_fork_edits (
  organization text NOT NULL,
  fork_id uuid NOT NULL,
  history_position bigint NOT NULL,
  edited_by text NOT NULL,
  edit_kind text NOT NULL CHECK (edit_kind IN ('user_message','tool_result','stage_output','assistant_text')),
  body_ref uuid NOT NULL,
  audit_id uuid NOT NULL,
  PRIMARY KEY (organization,fork_id,history_position),
  FOREIGN KEY (organization,fork_id,history_position)
    REFERENCES agent_fork_sources (organization,fork_id,history_position),
  FOREIGN KEY (organization,audit_id) REFERENCES agent_audit (organization,id)
);
ALTER TABLE agent_fork_edits ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_fork_edits FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_fork_edits
  USING (organization = NULLIF(current_setting('dream_agent.organization', true), '')
    OR (current_user = 'agent_runtime' AND current_setting('dream_agent.scope', true) = 'runtime'));
CREATE TRIGGER agent_preserve_fork_edits
  BEFORE UPDATE OR DELETE OR TRUNCATE ON agent_fork_edits
  FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();

-- Capture the effective parent correction for each inherited position.
-- The source step and its completed effect always retain their original IDs.
ALTER TABLE agent_fork_sources ADD COLUMN edit_origin uuid,
  ADD CONSTRAINT agent_edit_origin FOREIGN KEY (organization,edit_origin,history_position)
    REFERENCES agent_fork_edits (organization,fork_id,history_position);

CREATE FUNCTION agent_inherit_edit() RETURNS trigger
LANGUAGE plpgsql AS $body$
BEGIN
  SELECT coalesce(e.fork_id,p.edit_origin) INTO NEW.edit_origin
    FROM agent_sessions child
    JOIN agent_fork_sources p ON (p.organization,p.fork_id,p.history_position)
      = (child.organization,child.forked_from,NEW.history_position)
    LEFT JOIN agent_fork_edits e ON (e.organization,e.fork_id,e.history_position)
      = (p.organization,p.fork_id,p.history_position)
    WHERE child.organization = NEW.organization AND child.id = NEW.fork_id
      AND (p.source_session_id,p.source_run_id,p.source_sequence)
        = (NEW.source_session_id,NEW.source_run_id,NEW.source_sequence);
  RETURN NEW;
END
$body$;
CREATE TRIGGER agent_capture_edit BEFORE INSERT ON agent_fork_sources
  FOR EACH ROW EXECUTE FUNCTION agent_inherit_edit();

-- The source reader always returns original evidence. The context projection
-- replaces only the selected body, never the call or its recorded outcome.
ALTER FUNCTION agent_load_history(text,uuid,uuid[]) RENAME TO agent_load_source_facts;
CREATE FUNCTION agent_load_history(tenant text, session_key uuid, readable_runs uuid[])
RETURNS TABLE (
  history_position bigint, source_session_id uuid, source_sequence bigint, source_run_id uuid,
  kind text, state text, definition_version text, call_id text, workflow_key text,
  payload_ref uuid, result_ref uuid, started_at timestamptz, finished_at timestamptz
) LANGUAGE sql STABLE AS $body$
  SELECT h.history_position,h.source_session_id,h.source_sequence,h.source_run_id,
    h.kind,h.state,h.definition_version,h.call_id,h.workflow_key,
    CASE WHEN e.edit_kind = 'user_message' THEN e.body_ref ELSE h.payload_ref END,
    CASE WHEN e.edit_kind <> 'user_message' THEN e.body_ref ELSE h.result_ref END,
    h.started_at,h.finished_at
  FROM agent_load_source_facts(tenant,session_key,readable_runs) h
  LEFT JOIN agent_fork_sources f ON (f.organization,f.fork_id,f.history_position)
    = (tenant,session_key,h.history_position)
  LEFT JOIN agent_fork_edits local_edit
    ON (local_edit.organization,local_edit.fork_id,local_edit.history_position)
     = (f.organization,f.fork_id,f.history_position)
  LEFT JOIN agent_fork_edits e ON (e.organization,e.fork_id,e.history_position)
    = (tenant,coalesce(local_edit.fork_id,f.edit_origin),h.history_position)
  ORDER BY h.history_position
$body$;

-- The store supplies current permissions and the authenticated principal.
-- The caller writes any replacement body in the same transaction. The
-- persistent audit contains no user text or tool results.
CREATE FUNCTION agent_save_fork(
  tenant text, source_id uuid, cut bigint, destination_id uuid,
  editor text, readable_runs uuid[], replacement text, content_id uuid, audit_key uuid
) RETURNS uuid LANGUAGE plpgsql AS $body$
DECLARE
  source_step record;
BEGIN
  IF editor IS NULL OR editor = '' OR (replacement IS NULL) <> (content_id IS NULL) THEN
    RAISE EXCEPTION 'Incomplete fork attribution or edit' USING ERRCODE = 'check_violation';
  END IF;
  PERFORM agent_fork_session(tenant,source_id,cut,destination_id,editor,readable_runs);
  SELECT * INTO STRICT source_step FROM agent_load_source_facts(tenant,destination_id,readable_runs)
    WHERE history_position = cut;
  IF replacement IS NOT NULL AND (
    source_step.state <> 'finished' OR (source_step.kind,replacement) NOT IN (
      ('user_message','user_message'),('tool_call','tool_result'),
      ('workflow_step','stage_output'),('model_call','assistant_text')
    )
  ) THEN
    RAISE EXCEPTION 'Edit does not match a completed step'
      USING ERRCODE = 'check_violation', DETAIL = source_step.kind;
  END IF;
  INSERT INTO agent_audit (id,organization,run_id,actor,agent_refs,event,target,outcome,detail_ref)
    VALUES (audit_key,tenant,source_step.source_run_id,editor,'{}',
      CASE WHEN replacement IS NULL THEN 'session.forked' ELSE 'session.edited' END,
      destination_id::text,'created',content_id);
  IF replacement IS NOT NULL THEN
    INSERT INTO agent_fork_edits
      (organization,fork_id,history_position,edited_by,edit_kind,body_ref,audit_id)
      VALUES (tenant,destination_id,cut,editor,replacement,content_id,audit_key);
  END IF;
  RETURN destination_id;
END
$body$;
UPDATE agent_schema_version SET version = 12;

--- migration:down
DROP FUNCTION agent_save_fork(text,uuid,bigint,uuid,text,uuid[],text,uuid,uuid);
DROP FUNCTION agent_load_history(text,uuid,uuid[]);
ALTER FUNCTION agent_load_source_facts(text,uuid,uuid[]) RENAME TO agent_load_history;
DROP TRIGGER agent_capture_edit ON agent_fork_sources;
DROP FUNCTION agent_inherit_edit();
ALTER TABLE agent_fork_sources DROP COLUMN edit_origin;
DROP TABLE agent_fork_edits;
ALTER TABLE agent_audit DROP CONSTRAINT agent_audit_tenant_key;
UPDATE agent_schema_version SET version = 11;

--- migration:end

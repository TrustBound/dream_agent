--- migration:up
-- Keep route identity after content removal. The protected plan carries
-- the target input. The classifier slot owns its original typed choice.
CREATE TABLE agent_workflow_routes (
  organization text NOT NULL,
  parent_id uuid NOT NULL,
  parent_session uuid NOT NULL,
  group_sequence bigint NOT NULL,
  classifier_id uuid NOT NULL,
  classifier_ref uuid NOT NULL,
  classifier_version text NOT NULL,
  choice_ref uuid NOT NULL,
  target_slot text NOT NULL,
  target_ref uuid NOT NULL,
  target_version text NOT NULL,
  PRIMARY KEY (organization,parent_session,group_sequence),
  UNIQUE (organization,classifier_id),
  FOREIGN KEY (organization,parent_session,group_sequence,parent_id)
    REFERENCES agent_steps(organization,session_id,sequence,run_id),
  FOREIGN KEY (organization,classifier_id)
    REFERENCES agent_workflow_children(organization,child_id),
  FOREIGN KEY (organization,classifier_ref,classifier_version)
    REFERENCES agent_definitions,
  FOREIGN KEY (organization,target_ref,target_version)
    REFERENCES agent_definitions
);

ALTER TABLE agent_workflow_routes ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_workflow_routes FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_workflow_routes
  USING (
    organization = NULLIF(current_setting('dream_agent.organization',true),'')
    OR (current_user = 'agent_runtime' AND current_setting('dream_agent.scope',true) = 'runtime')
  );
CREATE TRIGGER agent_keep_workflow_routes
BEFORE UPDATE OR DELETE OR TRUNCATE ON agent_workflow_routes
FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();

-- The authorized adapter verifies the classifier result against the pinned
-- route and supplies the protected Plan. Commit before admitting its target.
CREATE FUNCTION agent_save_workflow_route(
  tenant text, parent_key uuid, worker uuid, claim bigint, expected_version uuid,
  classifier_slot text, classifier_ref uuid, classifier_version text, choice_ref uuid,
  target_group text, target_slot text, target_ref uuid, target_version text, plan_ref uuid
) RETURNS agent_steps LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  parent agent_runs;
  classifier uuid;
  batch agent_steps;
BEGIN
  parent := agent_lock_worker(tenant,parent_key,worker,claim);
  IF parent.status <> 'running' OR parent.run_version IS DISTINCT FROM expected_version
     OR target_group IS NULL OR plan_ref IS NULL THEN
    RAISE EXCEPTION 'Route parent or plan unavailable' USING ERRCODE='55000';
  END IF;
  SELECT w.child_id INTO classifier
    FROM agent_workflow_children w
    JOIN agent_steps s ON (s.organization,s.session_id,s.sequence)=(w.organization,w.parent_session,w.slot_sequence)
    JOIN agent_runs c ON (c.organization,c.id)=(w.organization,w.child_id)
    WHERE w.organization=tenant AND w.parent_id=parent.id AND w.parent_session=parent.session_id
      AND s.run_id=parent.id AND s.definition_version=parent.definition_version
      AND s.kind='workflow_step' AND s.workflow_key=classifier_slot AND s.state='finished'
      AND s.result_ref=choice_ref AND c.status='finished'
      AND c.agent_ref=classifier_ref AND c.definition_version=classifier_version
    FOR SHARE OF c;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Classifier result unavailable' USING ERRCODE='55000';
  END IF;
  batch := agent_start_step(tenant,parent.id,worker,claim,'workflow_step',NULL,target_group,plan_ref,'{}');
  INSERT INTO agent_workflow_routes VALUES
    (tenant,parent.id,parent.session_id,batch.sequence,classifier,classifier_ref,
     classifier_version,choice_ref,target_slot,target_ref,target_version);
  RETURN batch;
END
$body$;

-- All workflow admissions use the existing child operation. A mismatched
-- selection rolls back the slot, child run, session and spawn together.
CREATE FUNCTION agent_check_route_target() RETURNS trigger
LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  route agent_workflow_routes;
BEGIN
  SELECT * INTO route FROM agent_workflow_routes
    WHERE organization=NEW.organization AND parent_session=NEW.parent_session
      AND group_sequence=NEW.group_sequence;
  IF FOUND AND NOT EXISTS (
    SELECT FROM agent_runs c
      JOIN agent_steps s ON s.organization=c.organization AND s.run_id=c.parent_run_id
        AND s.session_id=NEW.parent_session AND s.sequence=NEW.slot_sequence
        AND s.workflow_key=route.target_slot
      WHERE c.organization=route.organization AND c.id=NEW.child_id
        AND c.parent_run_id=route.parent_id AND c.agent_ref=route.target_ref
        AND c.definition_version=route.target_version
  ) THEN
    RAISE EXCEPTION 'Selected workflow target changed' USING ERRCODE='55000';
  END IF;
  RETURN NEW;
END
$body$;
CREATE TRIGGER agent_check_route_target BEFORE INSERT ON agent_workflow_children
  FOR EACH ROW EXECUTE FUNCTION agent_check_route_target();

UPDATE agent_schema_version SET version = 33;

--- migration:down
DROP TRIGGER agent_check_route_target ON agent_workflow_children;
DROP FUNCTION agent_check_route_target();
DROP FUNCTION agent_save_workflow_route(text,uuid,uuid,bigint,uuid,text,uuid,text,uuid,text,text,uuid,text,uuid);
DROP TABLE agent_workflow_routes;
UPDATE agent_schema_version SET version = 32;

--- migration:end

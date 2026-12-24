--- migration:up
-- Register an optional team against specific member runs. Display labels
-- never select workers. The application still checks its current policy.
CREATE TABLE agent_teams (
  organization text NOT NULL,
  id uuid NOT NULL,
  root_run_id uuid NOT NULL,
  lead_id uuid NOT NULL,
  PRIMARY KEY (organization,id),
  UNIQUE (organization,id,root_run_id),
  FOREIGN KEY (organization,lead_id,root_run_id)
    REFERENCES agent_runs(organization,id,root_run_id)
);

CREATE TABLE agent_team_members (
  organization text NOT NULL,
  team_id uuid NOT NULL,
  root_run_id uuid NOT NULL,
  run_id uuid NOT NULL,
  PRIMARY KEY (organization,team_id,run_id),
  FOREIGN KEY (organization,team_id,root_run_id)
    REFERENCES agent_teams(organization,id,root_run_id),
  FOREIGN KEY (organization,run_id,root_run_id)
    REFERENCES agent_runs(organization,id,root_run_id)
);

CREATE TABLE agent_team_tasks (
  organization text NOT NULL,
  team_id uuid NOT NULL,
  id uuid NOT NULL,
  body_ref uuid NOT NULL,
  created_by uuid NOT NULL,
  status text NOT NULL CHECK(status IN ('pending','in_progress','completed')),
  claimed_by uuid,
  CHECK ((status='pending')=(claimed_by IS NULL)),
  PRIMARY KEY (organization,team_id,id),
  FOREIGN KEY (organization,team_id,created_by)
    REFERENCES agent_team_members(organization,team_id,run_id),
  FOREIGN KEY (organization,team_id,claimed_by)
    REFERENCES agent_team_members(organization,team_id,run_id)
);

-- Retain dependencies after completion. Compute current blockers by
-- joining against the same team's current status, including after restart.
CREATE TABLE agent_team_dependencies (
  organization text NOT NULL,
  team_id uuid NOT NULL,
  task_id uuid NOT NULL,
  prerequisite uuid NOT NULL,
  PRIMARY KEY (organization,team_id,task_id,prerequisite),
  CHECK (task_id<>prerequisite),
  FOREIGN KEY (organization,team_id,task_id)
    REFERENCES agent_team_tasks(organization,team_id,id),
  FOREIGN KEY (organization,team_id,prerequisite)
    REFERENCES agent_team_tasks(organization,team_id,id)
);

CREATE FUNCTION agent_guard_team_task() RETURNS trigger LANGUAGE plpgsql AS $body$
BEGIN
  IF TG_OP='UPDATE' AND ((OLD.status='pending' AND NEW.status='in_progress')
     OR (OLD.status='in_progress' AND NEW.status='completed' AND OLD.claimed_by=NEW.claimed_by)) THEN
    OLD.status := NEW.status;
    OLD.claimed_by := NEW.claimed_by;
    IF NEW IS NOT DISTINCT FROM OLD THEN
      RETURN NEW;
    END IF;
  END IF;
  RAISE EXCEPTION 'Invalid team task transition' USING ERRCODE = 'check_violation';
END
$body$;
CREATE TRIGGER agent_task_transition BEFORE UPDATE OR DELETE ON agent_team_tasks
  FOR EACH ROW EXECUTE FUNCTION agent_guard_team_task();
CREATE TRIGGER agent_task_preserve BEFORE TRUNCATE ON agent_team_tasks
  FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();

ALTER TABLE agent_teams ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_teams FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_teams
  USING (
    organization = NULLIF(current_setting('dream_agent.organization',true),'')
    OR (current_user = 'agent_runtime' AND current_setting('dream_agent.scope',true) = 'runtime')
  );
CREATE TRIGGER agent_teams_preserve
  BEFORE UPDATE OR DELETE OR TRUNCATE ON agent_teams
  FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();

ALTER TABLE agent_team_members ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_team_members FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_team_members
  USING (
    organization = NULLIF(current_setting('dream_agent.organization',true),'')
    OR (current_user = 'agent_runtime' AND current_setting('dream_agent.scope',true) = 'runtime')
  );
CREATE TRIGGER agent_team_members_preserve
  BEFORE UPDATE OR DELETE OR TRUNCATE ON agent_team_members
  FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();

ALTER TABLE agent_team_tasks ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_team_tasks FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_team_tasks
  USING (
    organization = NULLIF(current_setting('dream_agent.organization',true),'')
    OR (current_user = 'agent_runtime' AND current_setting('dream_agent.scope',true) = 'runtime')
  );

ALTER TABLE agent_team_dependencies ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_team_dependencies FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_team_dependencies
  USING (
    organization = NULLIF(current_setting('dream_agent.organization',true),'')
    OR (current_user = 'agent_runtime' AND current_setting('dream_agent.scope',true) = 'runtime')
  );
CREATE TRIGGER agent_team_dependencies_preserve
  BEFORE UPDATE OR DELETE OR TRUNCATE ON agent_team_dependencies
  FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();

CREATE FUNCTION agent_register_team(
  tenant text, team uuid, lead uuid, worker uuid, claim bigint, expected_version uuid, members uuid[]
) RETURNS agent_teams LANGUAGE plpgsql AS $body$
DECLARE
  selected agent_runs;
  enrolled agent_teams;
BEGIN
  selected := agent_lock_worker(tenant,lead,worker,claim);
  IF selected.run_version IS DISTINCT FROM expected_version OR members IS NULL THEN
    RAISE EXCEPTION 'Team needs the current lead and a member list' USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  INSERT INTO agent_teams(organization,id,root_run_id,lead_id)
    VALUES(tenant,team,selected.root_run_id,lead) RETURNING * INTO enrolled;
  INSERT INTO agent_team_members(organization,team_id,root_run_id,run_id)
    SELECT DISTINCT tenant,team,selected.root_run_id,participant
      FROM unnest(array_prepend(lead,members)) participant;
  RETURN enrolled;
END
$body$;

CREATE TYPE agent_team_actor AS (
  organization text, team_id uuid, member uuid, worker uuid, generation bigint, run_version uuid
);

CREATE FUNCTION agent_lock_team_member(actor agent_team_actor)
RETURNS void LANGUAGE plpgsql AS $body$
DECLARE
  current_run agent_runs;
BEGIN
  current_run := agent_lock_worker(actor.organization,actor.member,actor.worker,actor.generation);
  IF current_run.run_version IS DISTINCT FROM actor.run_version OR NOT EXISTS(
      SELECT FROM agent_team_members m
      WHERE (m.organization,m.team_id,m.run_id,m.root_run_id)
        =(actor.organization,actor.team_id,actor.member,current_run.root_run_id)) THEN
    RAISE EXCEPTION 'Team member unavailable' USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
END
$body$;

CREATE FUNCTION agent_create_team_task(
  actor agent_team_actor, task uuid, body_ref uuid, prerequisites uuid[]
) RETURNS agent_team_tasks LANGUAGE plpgsql AS $body$
DECLARE
  saved agent_team_tasks;
BEGIN
  PERFORM agent_lock_team_member(actor);
  IF prerequisites IS NULL THEN
    RAISE EXCEPTION 'Supply the dependencies of this task' USING ERRCODE = 'invalid_parameter_value';
  END IF;
  INSERT INTO agent_team_tasks(organization,team_id,id,body_ref,created_by,status)
    VALUES(actor.organization,actor.team_id,task,body_ref,actor.member,'pending') RETURNING * INTO saved;
  INSERT INTO agent_team_dependencies(organization,team_id,task_id,prerequisite)
    SELECT DISTINCT actor.organization,actor.team_id,task,required FROM unnest(prerequisites) required;
  RETURN saved;
END
$body$;

CREATE FUNCTION agent_claim_team_task(actor agent_team_actor, task uuid)
RETURNS agent_team_tasks LANGUAGE plpgsql AS $body$
DECLARE
  saved agent_team_tasks;
BEGIN
  PERFORM agent_lock_team_member(actor);
  UPDATE agent_team_tasks t SET status='in_progress',claimed_by=actor.member
    WHERE (t.organization,t.team_id,t.id)=(actor.organization,actor.team_id,task)
      AND t.status='pending' AND NOT EXISTS(
        SELECT FROM agent_team_dependencies d JOIN agent_team_tasks p
          ON (p.organization,p.team_id,p.id)=(d.organization,d.team_id,d.prerequisite)
        WHERE (d.organization,d.team_id,d.task_id)=(t.organization,t.team_id,t.id)
          AND p.status<>'completed')
    RETURNING * INTO saved;
  RETURN saved;
END
$body$;

CREATE FUNCTION agent_complete_team_task(actor agent_team_actor, task uuid)
RETURNS agent_team_tasks LANGUAGE plpgsql AS $body$
DECLARE
  saved agent_team_tasks;
BEGIN
  PERFORM agent_lock_team_member(actor);
  UPDATE agent_team_tasks SET status='completed'
    WHERE (organization,team_id,id,claimed_by)=(actor.organization,actor.team_id,task,actor.member)
      AND status='in_progress'
    RETURNING * INTO saved;
  RETURN saved;
END
$body$;

CREATE FUNCTION agent_load_team_tasks(tenant text, team uuid, member uuid)
RETURNS TABLE(task agent_team_tasks, blocked_by uuid[]) LANGUAGE sql STABLE AS $body$
  SELECT t,ARRAY(
    SELECT d.prerequisite FROM agent_team_dependencies d JOIN agent_team_tasks p
      ON (p.organization,p.team_id,p.id)=(d.organization,d.team_id,d.prerequisite)
    WHERE (d.organization,d.team_id,d.task_id)=(t.organization,t.team_id,t.id)
      AND p.status<>'completed' ORDER BY d.prerequisite)
  FROM agent_team_tasks t JOIN agent_team_members m USING(organization,team_id)
  WHERE (t.organization,t.team_id,m.run_id)=(tenant,team,member) ORDER BY t.id
$body$;

UPDATE agent_schema_version SET version=35;

--- migration:down
DROP FUNCTION agent_load_team_tasks(text,uuid,uuid);
DROP FUNCTION agent_complete_team_task(agent_team_actor,uuid);
DROP FUNCTION agent_claim_team_task(agent_team_actor,uuid);
DROP FUNCTION agent_create_team_task(agent_team_actor,uuid,uuid,uuid[]);
DROP FUNCTION agent_lock_team_member(agent_team_actor);
DROP TYPE agent_team_actor;
DROP FUNCTION agent_register_team(text,uuid,uuid,uuid,bigint,uuid,uuid[]);
DROP TABLE agent_team_dependencies,agent_team_tasks,agent_team_members,agent_teams;
DROP FUNCTION agent_guard_team_task();
UPDATE agent_schema_version SET version=34;

--- migration:end

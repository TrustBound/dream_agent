GRANT SELECT,INSERT,UPDATE,DELETE ON agent_action_attempts TO fixture_writer;
BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_action_attempts),
  'never invent attempt IDs for existing dispatches');
INSERT INTO agent_content_bodies VALUES
  ('red',pg_temp.id(69030),'refund 40'),('red',pg_temp.id(69031),'refund 40'),
  ('red',pg_temp.id(69032),'refund 60');
INSERT INTO agent_action_revisions VALUES
  ('red',pg_temp.id(69040),pg_temp.id(69050),pg_temp.id(69030)),
  ('red',pg_temp.id(69041),pg_temp.id(69051),pg_temp.id(69031)),
  ('red',pg_temp.id(69040),pg_temp.id(69052),pg_temp.id(69032));
INSERT INTO agent_sessions(organization,id,created_by)
  SELECT 'red',pg_temp.id(n+1),'lee' FROM unnest(ARRAY[69000,69010]) n;
INSERT INTO agent_run_trees(organization,root_run_id,generation)
  SELECT 'red',pg_temp.id(n),0 FROM unnest(ARRAY[69000,69010]) n;
SELECT agent_claim_tree('red',pg_temp.id(n),pg_temp.id(n+3),9007199254740993)
  FROM unnest(ARRAY[69000,69010]) n;
INSERT INTO agent_runs(organization,id,session_id,agent_ref,agent_name,definition_version,
  run_version,root_run_id,depth,agent_path,agent_refs,status,started_by,started_by_roles,limits,mode,driver)
  SELECT organization,pg_temp.id(n),pg_temp.id(n+1),pg_temp.id(69004),'worker','v1',
    pg_temp.id(n+2),pg_temp.id(n),0,agent_path,ARRAY[pg_temp.id(69004)],'running',
    started_by,started_by_roles,limits,mode,driver FROM agent_runs CROSS JOIN unnest(ARRAY[69000,69010]) n
    WHERE organization='red' AND id=pg_temp.id(8100);
CREATE FUNCTION pg_temp.attempt(n integer,action_id integer,revision_id integer,details integer,
  attempt integer,wire text) RETURNS agent_action_attempts LANGUAGE sql AS $$
  SELECT agent_start_action_attempt('red',pg_temp.id(n),pg_temp.id(n+3),1,pg_temp.id(n+2),
    pg_temp.id(action_id),pg_temp.id(revision_id),pg_temp.id(details),pg_temp.id(attempt),wire)
$$;
SELECT pg_temp.attempt(69000,69040,69050,69030,69060,'first request');
COMMIT;
BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
SELECT pg_temp.attempt(69010,69040,69050,69030,69061,'new request');
SELECT pg_temp.attempt(69010,69041,69051,69031,69062,'new request');
SELECT pg_temp.reject($q$SELECT pg_temp.attempt(69010,69040,69050,69032,69063,'changed details')$q$,'55000');
SELECT pg_temp.reject($q$SELECT pg_temp.attempt(69010,69040,69051,69031,69064,'wrong revision')$q$,'55000');
SELECT pg_temp.reject($q$SELECT pg_temp.attempt(69010,69040,69050,69030,69060,'reused attempt')$q$,'23505');
SELECT pg_temp.reject($q$INSERT INTO agent_action_attempts
  SELECT organization,pg_temp.id(69068),action_ref,revision,details_ref,run_id,session_id,sequence
    FROM agent_action_attempts WHERE attempt_id=pg_temp.id(69060)$q$,'55000');
SELECT pg_temp.verify((SELECT count(*)=2 AND count(DISTINCT run_id)=2 AND count(DISTINCT attempt_id)=2
  FROM agent_action_attempts WHERE action_ref=pg_temp.id(69040)),
  'one intentional refund across two runs and provider calls');
SELECT pg_temp.verify((SELECT count(DISTINCT a.action_ref)=2 AND count(DISTINCT b.body)=1
  AND count(DISTINCT s.call_id)=1 FROM agent_action_attempts a
  JOIN agent_steps s USING(organization,run_id,session_id,sequence)
  JOIN agent_content_bodies b ON (b.organization,b.reference)=(a.organization,a.details_ref)
  WHERE a.run_id=pg_temp.id(69010)), 'same amount and provider call do not identify intent');
DELETE FROM agent_content_bodies WHERE reference=pg_temp.id(69030);
SELECT pg_temp.reject($q$SELECT pg_temp.attempt(69010,69040,69050,69030,69065,'missing details')$q$,'55000');
SELECT pg_temp.verify((SELECT count(*)=2 FROM agent_steps WHERE run_id=pg_temp.id(69010)),
  'failed attempt writes leave no dispatch or step');
COMMIT;
BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('blue');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_action_attempts),'no foreign attempts are visible');
COMMIT;

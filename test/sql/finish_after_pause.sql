-- A committed pause, takeover and successful completion before a remote
-- observer can read. Keep the accepted version as the observation origin.
SET ROLE fixture_writer;
SET dream_agent.organization='red';
BEGIN;
INSERT INTO agent_sessions(organization,id,created_by) VALUES('red',pg_temp.id(89401),'lee');
INSERT INTO agent_run_trees(organization,root_run_id,generation) VALUES('red',pg_temp.id(89400),0);
SELECT agent_claim_tree('red',pg_temp.id(89400),pg_temp.id(89410),9007199254740993);
INSERT INTO agent_runs(organization,id,session_id,agent_ref,agent_name,definition_version,
  run_version,root_run_id,depth,agent_path,agent_refs,status,started_by,started_by_roles,limits,mode,driver)
  SELECT organization,pg_temp.id(89400),pg_temp.id(89401),pg_temp.id(89403),'worker','v1',
    pg_temp.id(89402),pg_temp.id(89400),0,agent_path,ARRAY[pg_temp.id(89403)],'running',
    started_by,started_by_roles,limits,mode,'automatic' FROM agent_runs
    WHERE organization='red' AND id=pg_temp.id(8100);
INSERT INTO agent_feeds(organization,id,root_run_id) VALUES ('red',pg_temp.id(89404),pg_temp.id(89400));
COMMIT;
UPDATE agent_runs SET status='waiting',run_version=pg_temp.id(89405) WHERE id=pg_temp.id(89400);
SELECT pg_temp.verify(agent_observe_run('red',pg_temp.id(89400),pg_temp.id(89402),'on_pause_or_finish')
    =pg_temp.id(89405) AND agent_observe_run('red',pg_temp.id(89400),pg_temp.id(89402),'on_finish') IS NULL,
  'only the pause observer returns at this commit');
UPDATE agent_run_trees SET lease_until='-infinity' WHERE root_run_id=pg_temp.id(89400);
BEGIN;
SELECT agent_claim_tree('red',pg_temp.id(89400),pg_temp.id(89411),9007199254740993);
SELECT agent_resume_member('red',pg_temp.id(89400),pg_temp.id(89411),2,pg_temp.id(89405),pg_temp.id(89406));
SELECT agent_start_step('red',pg_temp.id(89400),pg_temp.id(89411),2,'run_finished',NULL,NULL,NULL,'{}');
COMMIT;
BEGIN;
SELECT agent_complete_run(ROW('red',pg_temp.id(89400),pg_temp.id(89411),2,1,pg_temp.id(89407),
    '{}','{}','{}','{}')::agent_batch_finish,pg_temp.id(89406),pg_temp.id(89408));
SELECT pg_temp.verify(agent_observe_run('red',pg_temp.id(89400),pg_temp.id(89402),'on_finish') IS NULL,
  'a writer must not surface its uncommitted result');
COMMIT;

GRANT SELECT, INSERT, UPDATE, DELETE ON agent_background_helpers TO fixture_writer;
SET ROLE fixture_writer;
BEGIN;
SET LOCAL dream_agent.organization='red';
-- Independent automatic and manual parents. A third stays busy until the
-- report has committed. The last is used by the competing park test.
CREATE TEMPORARY TABLE parents(id integer);
INSERT INTO parents VALUES (8300),(8400),(8500),(8600),(8700);
INSERT INTO agent_sessions(organization,id,created_by,input_order)
  SELECT 'red',pg_temp.id(id+1),'lee','shared' FROM parents;
INSERT INTO agent_run_trees(organization,root_run_id,owner,generation,lease_until)
  SELECT t.organization,pg_temp.id(p.id),t.owner,t.generation,t.lease_until
    FROM agent_run_trees t CROSS JOIN parents p
    WHERE t.organization='red' AND t.root_run_id=pg_temp.id(8200);
INSERT INTO agent_runs(organization,id,session_id,agent_ref,agent_name,definition_version,
    run_version,root_run_id,depth,agent_path,agent_refs,status,started_by,started_by_roles,
    limits,mode,driver)
  SELECT r.organization,pg_temp.id(p.id),pg_temp.id(p.id+1),r.agent_ref,r.agent_name,
    r.definition_version,pg_temp.id(p.id+2),pg_temp.id(p.id),0,r.agent_path,r.agent_refs,'running',
    r.started_by,r.started_by_roles,r.limits,r.mode,CASE p.id WHEN 8400 THEN 'manual' ELSE 'automatic' END
    FROM agent_runs r CROSS JOIN parents p
    WHERE r.organization='red' AND r.id=pg_temp.id(8200);

CREATE FUNCTION pg_temp.background(n integer)
RETURNS agent_steps LANGUAGE sql AS $$
  SELECT agent_start_background_helper('red',pg_temp.id(n),pg_temp.id(401),2,pg_temp.id(n+2),
    ROW(pg_temp.id(n+10),pg_temp.id(n+11),pg_temp.id(n+12),pg_temp.id(72),
        'research','v2','shared',pg_temp.id(n+13))::agent_helper_start,pg_temp.id(n+20))
$$;
CREATE FUNCTION pg_temp.park(n integer)
RETURNS agent_runs LANGUAGE sql AS $$
  SELECT agent_park_for_helpers('red',pg_temp.id(n),pg_temp.id(401),2,
    pg_temp.id(n+2),pg_temp.id(n+3))
$$;
CREATE FUNCTION pg_temp.take(n integer, version_offset integer, generation bigint)
RETURNS agent_steps LANGUAGE sql AS $$
  SELECT agent_take_helper_report('red',pg_temp.id(n),pg_temp.id(401),generation,
    pg_temp.id(n+version_offset),pg_temp.id(n+4),pg_temp.id(n+20))
$$;
CREATE FUNCTION pg_temp.finish(n integer)
RETURNS agent_steps LANGUAGE sql AS $$
  SELECT agent_finish_step('red',pg_temp.id(n),pg_temp.id(401),2,2,NULL,'{}','{}','{}','{}')
$$;

SELECT pg_temp.verify((pg_temp.park(8300)).status='running','no helper to wait for');
SELECT pg_temp.background(id) FROM parents;
COMMIT;

BEGIN;
SET LOCAL dream_agent.organization='red';
SELECT agent_finish_step('red',pg_temp.id(id),pg_temp.id(401),2,1,NULL,'{}','{}','{}','{}') FROM parents;
SELECT agent_finish_step('red',pg_temp.id(id+10),pg_temp.id(401),2,1,NULL,'{}','{}','{}','{}') FROM parents;
SELECT pg_temp.verify((pg_temp.park(id)).status='waiting','park the parent with an active child')
  FROM parents WHERE id IN (8300,8400,8600);
-- Keep two grandchildren on the execution-only tree while the lead waits.
SELECT FROM agent_start_helper('red',pg_temp.id(8610),pg_temp.id(401),2,pg_temp.id(8612),
  ROW(pg_temp.id(8630),pg_temp.id(8631),pg_temp.id(8632),pg_temp.id(73),
      'notes','v1','shared',pg_temp.id(8633))::agent_helper_start);
UPDATE agent_runs SET status='waiting',run_version=pg_temp.id(8634) WHERE id=pg_temp.id(8630);
SELECT FROM agent_start_helper('red',pg_temp.id(8610),pg_temp.id(401),2,pg_temp.id(8612),
  ROW(pg_temp.id(8640),pg_temp.id(8641),pg_temp.id(8642),pg_temp.id(74),
      'lookup','v1','shared',pg_temp.id(8643))::agent_helper_start);
SELECT agent_start_step('red',pg_temp.id(id+10),pg_temp.id(401),2,'run_finished',NULL,NULL,NULL,'{}') FROM parents;
COMMIT;

BEGIN;
SET LOCAL dream_agent.organization='red';
SELECT agent_finish_step('red',pg_temp.id(id+10),pg_temp.id(401),2,
  CASE id WHEN 8600 THEN 4 ELSE 2 END,pg_temp.id(id+14),'{}','{}','{}','{}') FROM parents;
UPDATE agent_runs r SET status='finished',run_version=pg_temp.id(p.id+15),finished_at=now()
  FROM parents p WHERE r.organization='red' AND r.id=pg_temp.id(p.id+10);
SELECT FROM agent_resume_member('red',pg_temp.id(8630),pg_temp.id(401),2,pg_temp.id(8634),pg_temp.id(8635));
SELECT agent_start_helper_report('red',pg_temp.id(id),pg_temp.id(401),2,pg_temp.id(id+10),
  pg_temp.id(id+15),CASE id WHEN 8600 THEN 4 ELSE 2 END) FROM parents;
COMMIT;

BEGIN;
SET LOCAL dream_agent.organization='red';
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_ready_wakeups() WHERE trigger_id=pg_temp.id(8320)),
  'starting a report does not announce completion');
SELECT pg_temp.finish(8300);
SELECT pg_temp.verify(EXISTS(SELECT FROM agent_ready_wakeups() WHERE trigger_id=pg_temp.id(8320)),
  'the finishing transaction sees both the report and target');
ROLLBACK;

BEGIN;
SET LOCAL dream_agent.organization='red';
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_ready_wakeups() WHERE trigger_id=pg_temp.id(8320))
  AND (SELECT state='started' FROM agent_steps WHERE session_id=pg_temp.id(8301) AND sequence=2),
  'rollback leaves no signal and an unfinished report');
SELECT pg_temp.finish(id) FROM parents WHERE id<>8700;
COMMIT;

BEGIN;
SET LOCAL dream_agent.organization='red';
SELECT pg_temp.verify((pg_temp.park(8500)).status='running','a report before parking keeps the parent runnable');
SELECT pg_temp.verify((pg_temp.take(8500,2,2)).payload_ref=pg_temp.id(8514),'take the earlier report');
SELECT pg_temp.verify((pg_temp.take(8400,3,2)).payload_ref=pg_temp.id(8414),'take a manual report');
SELECT pg_temp.verify((SELECT driver='manual' AND status='ready' FROM agent_runs WHERE id=pg_temp.id(8400)),
  'a manual run still requires an explicit advance');
SELECT pg_temp.reject('SELECT pg_temp.take(8600,3,2)','23514');
SELECT pg_temp.verify(EXISTS(SELECT FROM agent_ready_wakeups() WHERE trigger_id=pg_temp.id(8620)),
  'a full tree retains the wake-up');
UPDATE agent_runs SET status='waiting',run_version=pg_temp.id(8644) WHERE id=pg_temp.id(8640);
SELECT pg_temp.verify((pg_temp.take(8600,3,2)).payload_ref=pg_temp.id(8614),'resume when capacity is available');
SELECT pg_temp.reject('SELECT pg_temp.take(8300,2,2)','55000');
UPDATE agent_run_trees SET generation=generation+1 WHERE organization='red' AND root_run_id=pg_temp.id(8300);
SELECT pg_temp.reject('SELECT pg_temp.take(8300,3,2)','55000');
SET LOCAL dream_agent.organization='blue';
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_background_helpers),'no cross-tenant helper reference');
COMMIT;

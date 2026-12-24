SET ROLE fixture_writer;
BEGIN;
SET LOCAL dream_agent.organization='red';
INSERT INTO agent_sessions(organization,id,created_by,input_order)
  VALUES('red',pg_temp.id(8801),'lee','per_source');
INSERT INTO agent_run_trees(organization,root_run_id,owner,generation,lease_until)
  SELECT organization,pg_temp.id(8800),owner,generation,lease_until
  FROM agent_run_trees WHERE organization='red' AND root_run_id=pg_temp.id(8200);
INSERT INTO agent_runs(organization,id,session_id,agent_ref,agent_name,definition_version,
    run_version,root_run_id,depth,agent_path,agent_refs,status,started_by,started_by_roles,
    limits,mode,driver)
  SELECT organization,pg_temp.id(8800),pg_temp.id(8801),agent_ref,agent_name,definition_version,
    pg_temp.id(8802),pg_temp.id(8800),0,agent_path,agent_refs,'running',started_by,
    started_by_roles,limits,mode,driver FROM agent_runs WHERE id=pg_temp.id(8200);
SELECT FROM agent_start_step('red',pg_temp.id(8800),pg_temp.id(401),2,
  'user_message',NULL,NULL,pg_temp.id(8810),'{}');
COMMIT;

BEGIN;
SET LOCAL dream_agent.organization='red';
SELECT FROM agent_finish_step('red',pg_temp.id(8800),pg_temp.id(401),2,
  1,pg_temp.id(8811),'{}','{}','{}','{}');
SELECT FROM agent_start_step('red',pg_temp.id(8800),pg_temp.id(401),2,
  'model_call',NULL,NULL,NULL,ARRAY[ROW(pg_temp.id(8812),'example','small')::agent_billable_dispatch]);
INSERT INTO agent_exposure(organization,budget_id,attempt_id,price_version)
  VALUES('red',pg_temp.id(7301),pg_temp.id(8812),'catalog');
SELECT FROM agent_start_step('red',pg_temp.id(8800),pg_temp.id(401),2,
  'tool_call','correlation',NULL,pg_temp.id(8813),'{}');
INSERT INTO agent_decisions(organization,id,run_id,root_run_id,version,kind,asked_by,
  asked_by_refs,subject_ref,answered_by_role,timeline_ref,status)
  VALUES('red',pg_temp.id(8820),pg_temp.id(8800),pg_temp.id(8800),pg_temp.id(8821),
    'question','lead',ARRAY[pg_temp.id(70)],pg_temp.id(8822),'editor',pg_temp.id(8823),'open');
INSERT INTO agent_timers(organization,id,run_id,decision_id,decision_version,action,fire_at)
  SELECT 'red',pg_temp.id(n),pg_temp.id(8800),pg_temp.id(8820),pg_temp.id(n-3),'remind',now()
    FROM unnest(ARRAY[8824,8825]) n;
UPDATE agent_runs SET status='waiting',run_version=pg_temp.id(8803)
  WHERE organization='red' AND id=pg_temp.id(8800);
-- A dormant wait is a deliberate release. History survives the missing worker.
UPDATE agent_run_trees SET owner=NULL,lease_until=NULL
  WHERE organization='red' AND root_run_id=pg_temp.id(8800);
COMMIT;
RESET ROLE;

GRANT SELECT, INSERT, UPDATE, DELETE ON agent_process_starts,agent_process_exits TO fixture_writer;
SET ROLE fixture_writer;
BEGIN;
SET LOCAL dream_agent.organization='red';
INSERT INTO agent_sessions(organization,id,created_by,input_order)
  SELECT 'red',pg_temp.id(n),'lee','shared' FROM unnest(ARRAY[8901,8911]) n;
INSERT INTO agent_run_trees(organization,root_run_id,owner,generation,lease_until)
  SELECT organization,pg_temp.id(8900),owner,generation,lease_until
  FROM agent_run_trees WHERE organization='red' AND root_run_id=pg_temp.id(8200);
INSERT INTO agent_runs(organization,id,session_id,agent_ref,agent_name,definition_version,
    run_version,root_run_id,parent_run_id,depth,agent_path,agent_refs,status,started_by,started_by_roles,
    limits,mode,driver)
  SELECT organization,pg_temp.id(n),pg_temp.id(n+1),agent_ref,agent_name,definition_version,
    pg_temp.id(n+2),pg_temp.id(8900),CASE n WHEN 8910 THEN pg_temp.id(8900) END,depth,agent_path,
    agent_refs,'running',started_by,started_by_roles,limits,mode,driver FROM agent_runs
    CROSS JOIN unnest(ARRAY[8900,8910]) n
    WHERE id=pg_temp.id(n-700);

CREATE FUNCTION pg_temp.register(n integer,instance integer,threshold integer)
RETURNS void LANGUAGE sql AS $$
  SELECT agent_register_process('red',pg_temp.id(n),pg_temp.id(401),2,pg_temp.id(n+2),
    pg_temp.id(instance),threshold)
$$;
CREATE FUNCTION pg_temp.end_child(instance integer,claim bigint,ending text)
RETURNS agent_process_exits LANGUAGE sql AS $$
  SELECT agent_record_process_exit('red',pg_temp.id(8910),pg_temp.id(401),claim,
    pg_temp.id(8912),pg_temp.id(instance),ending)
$$;
SELECT pg_temp.reject('SELECT pg_temp.register(8900,8920,NULL)','22023');
SELECT pg_temp.reject('SELECT pg_temp.register(8900,8920,0)','22023');
SELECT pg_temp.reject('SELECT pg_temp.register(8900,8920,-1)','22023');
SELECT pg_temp.reject('SELECT pg_temp.register(8900,8920,2147483648::integer)','22003');
SELECT pg_temp.register(8900,8920,2147483647);
SELECT pg_temp.register(8910,8921,1);
SELECT pg_temp.reject('SELECT pg_temp.register(8910,8922,2147483647)','55000');
SELECT pg_temp.reject($q$SELECT pg_temp.end_child(8920,2,'crashed')$q$,'55000');
SELECT FROM pg_temp.end_child(8921,2,'parked');
SELECT pg_temp.register(8910,8922,1);
SELECT FROM pg_temp.end_child(8922,2,'transferred');
SELECT pg_temp.register(8910,8923,1);
SELECT FROM pg_temp.end_child(8923,2,'drained');
SELECT pg_temp.verify((SELECT crash_count=0 AND crash_threshold=1 FROM agent_runs WHERE id=pg_temp.id(8910)),
  'clean drain, handoff and parking leave the child counter unchanged');
SELECT pg_temp.reject($q$SELECT pg_temp.end_child(8923,2,'crashed')$q$,'55000');
SELECT pg_temp.register(8910,8924,1);
COMMIT;

BEGIN;
SET LOCAL dream_agent.organization='red';
SELECT FROM pg_temp.end_child(8924,2,'crashed');
ROLLBACK;

BEGIN;
SET LOCAL dream_agent.organization='red';
SELECT pg_temp.verify((SELECT crash_count=0 FROM agent_runs WHERE id=pg_temp.id(8910))
  AND NOT EXISTS(SELECT FROM agent_steps WHERE run_id=pg_temp.id(8910)),
  'rollback removes the process exit, crash charge and pending failure');
UPDATE agent_run_trees SET generation=generation+1 WHERE organization='red' AND root_run_id=pg_temp.id(8900);
SELECT pg_temp.reject($q$SELECT pg_temp.end_child(8924,2,'crashed')$q$,'55000');
SELECT pg_temp.reject($q$SELECT pg_temp.end_child(8924,3,'drained')$q$,'55000');
SELECT pg_temp.verify((pg_temp.end_child(8924,3,'crashed')).failure_sequence=1,
  'a confirmed death reaches the explicit first-crash threshold');
SELECT pg_temp.verify((pg_temp.end_child(8924,3,'crashed')).failure_sequence=1,
  'a duplicate observation resolves to the same pending failure');
SELECT pg_temp.verify((SELECT crash_count=1 FROM agent_runs WHERE id=pg_temp.id(8910))
  AND (SELECT crash_count=0 AND crash_threshold=2147483647 FROM agent_runs WHERE id=pg_temp.id(8900)),
  'only the affected member is charged once');
SELECT pg_temp.reject($q$SELECT agent_finish_crash('red',pg_temp.id(8910),pg_temp.id(401),3,
    pg_temp.id(8912),pg_temp.id(8913),'{}','{}','{}')$q$,'55000');
SELECT pg_temp.reject($q$SELECT agent_register_process('red',pg_temp.id(8910),pg_temp.id(401),3,
    pg_temp.id(8912),pg_temp.id(8925),1)$q$,'55000');
SET LOCAL dream_agent.organization='blue';
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_process_starts)
    AND NOT EXISTS(SELECT FROM agent_process_exits),'process identities honor tenant scope');
COMMIT;
RESET ROLE;

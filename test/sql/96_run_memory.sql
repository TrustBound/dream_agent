BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
INSERT INTO agent_sessions(organization,id,created_by)
  SELECT 'red',pg_temp.id(n+1),'lee' FROM unnest(ARRAY[79000,79010]) n;
INSERT INTO agent_run_trees(organization,root_run_id,generation) VALUES ('red',pg_temp.id(79000),0);
INSERT INTO agent_runs(organization,id,session_id,agent_ref,agent_name,definition_version,
    run_version,root_run_id,parent_run_id,depth,agent_path,agent_refs,status,started_by,started_by_roles,
    limits,mode,driver)
  SELECT organization,pg_temp.id(n),pg_temp.id(n+1),pg_temp.id(n+3),'worker','v1',
    pg_temp.id(n+2),pg_temp.id(79000),CASE WHEN n<>79000 THEN pg_temp.id(79000) END,depth,agent_path,
    CASE WHEN n=79000 THEN ARRAY[pg_temp.id(79003)] ELSE ARRAY[pg_temp.id(79003),pg_temp.id(n+3)] END,
    'running',started_by,started_by_roles,limits,mode,'automatic'
    FROM agent_runs CROSS JOIN unnest(ARRAY[79000,79010]) n
    WHERE organization='red' AND id=pg_temp.id(CASE WHEN n=79000 THEN 8200 ELSE 8210 END);

SELECT agent_claim_tree('red',pg_temp.id(79000),pg_temp.id(79080),9007199254740993);
SELECT agent_register_process('red',pg_temp.id(n),pg_temp.id(79080),1,pg_temp.id(n+2),pg_temp.id(n+5),3)
  FROM unnest(ARRAY[79000,79010]) n;
SELECT pg_temp.reject($q$SELECT FROM agent_stop_run_memory('red',pg_temp.id(79000),pg_temp.id(79080),1,pg_temp.id(79002),pg_temp.id(79005),pg_temp.id(79006),100000)$q$,'55000');
SELECT pg_temp.reject($q$SELECT FROM agent_stop_run_memory('red',pg_temp.id(79010),pg_temp.id(79080),2,pg_temp.id(79012),pg_temp.id(79015),pg_temp.id(79016),100000)$q$,'55000');
SELECT pg_temp.reject($q$SELECT FROM agent_stop_run_memory('red',pg_temp.id(79010),pg_temp.id(79080),1,pg_temp.id(79019),pg_temp.id(79015),pg_temp.id(79016),100000)$q$,'55000');
SELECT pg_temp.reject($q$SELECT FROM agent_stop_run_memory('red',pg_temp.id(79010),pg_temp.id(79080),1,pg_temp.id(79012),pg_temp.id(79005),pg_temp.id(79016),100000)$q$,'55000');
SELECT pg_temp.reject($q$SELECT FROM agent_stop_run_memory('red',pg_temp.id(79010),pg_temp.id(79080),1,pg_temp.id(79012),pg_temp.id(79015),pg_temp.id(79016),0)$q$,'23514');
SELECT pg_temp.reject($q$SELECT agent_record_process_exit('red',pg_temp.id(79010),pg_temp.id(79080),1,pg_temp.id(79012),pg_temp.id(79015),'memory')$q$,'23514');
SELECT FROM agent_stop_run_memory('red',pg_temp.id(79010),pg_temp.id(79080),1,pg_temp.id(79012),pg_temp.id(79015),pg_temp.id(79016),100000);
SELECT pg_temp.reject($q$SELECT FROM agent_stop_run_memory('red',pg_temp.id(79010),pg_temp.id(79080),1,pg_temp.id(79012),pg_temp.id(79015),pg_temp.id(79016),100000)$q$,'55000');
SELECT pg_temp.reject($q$SELECT agent_register_process('red',pg_temp.id(79010),pg_temp.id(79080),1,pg_temp.id(79016),pg_temp.id(79017),3)$q$,'55000');
SELECT pg_temp.verify((SELECT status='finished' AND crash_count=0 AND run_version=pg_temp.id(79016)
  AND outcome='{"status":"stopped_at_limit","reason":"memory","words":100000}'::jsonb
  FROM agent_runs WHERE organization='red' AND id=pg_temp.id(79010)), 'terminal memory outcome without a crash');
SELECT pg_temp.verify((SELECT count(*)=1 FROM agent_recovery_processes('red',pg_temp.id(79010),pg_temp.id(79016)) p
  JOIN agent_steps s ON (s.organization,s.run_id,s.sequence)=('red',pg_temp.id(79010),(p.recorded).failure_sequence)
  WHERE (p.recorded).ending='memory' AND (p.recorded).memory_words=100000
    AND s.state='finished' AND s.kind='run_finished'), 'recover the exact exit and terminal fact');
ROLLBACK;

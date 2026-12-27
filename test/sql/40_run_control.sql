SET ROLE fixture_migrator;
GRANT SELECT ON agent_run_controls TO agent_runtime;
GRANT SELECT,INSERT ON agent_run_controls,agent_tool_dispatches,agent_tool_evidence TO fixture_writer;
SELECT pg_temp.verify(row_security_active('agent_tool_evidence') AND row_security_active('agent_tool_dispatches'),
  'evidence and dispatch require organization scope');
RESET ROLE;
SET ROLE fixture_writer;
BEGIN;
SELECT agent_use_organization('red');
-- fixture
INSERT INTO agent_sessions(organization,id,created_by,input_order)
  SELECT 'red',pg_temp.id(n+1),'lee','shared' FROM unnest(ARRAY[30000,30010,30020,30030]) n;
INSERT INTO agent_run_trees(organization,root_run_id,owner,generation,lease_until)
  SELECT organization,pg_temp.id(30000),pg_temp.id(30080),2,lease_until FROM agent_run_trees
    WHERE organization='red' AND root_run_id=pg_temp.id(8200);
INSERT INTO agent_runs(organization,id,session_id,agent_ref,agent_name,definition_version,
    run_version,root_run_id,parent_run_id,depth,agent_path,agent_refs,status,started_by,started_by_roles,
    limits,mode,driver)
  SELECT organization,pg_temp.id(n),pg_temp.id(n+1),pg_temp.id(n+3),'worker','v1',
    pg_temp.id(n+2),pg_temp.id(30000),CASE WHEN n<>30000 THEN pg_temp.id(30000) END,depth,agent_path,
    CASE WHEN n=30000 THEN ARRAY[pg_temp.id(30003)] ELSE ARRAY[pg_temp.id(30003),pg_temp.id(n+3)] END,
    CASE WHEN n=30000 THEN 'waiting' ELSE 'running' END,started_by,started_by_roles,limits,mode,
    CASE WHEN n=30030 THEN 'manual' ELSE 'automatic' END
    FROM agent_runs CROSS JOIN unnest(ARRAY[30000,30010,30020,30030]) n
    WHERE organization='red' AND id=pg_temp.id(CASE WHEN n=30000 THEN 8200 ELSE 8210 END);
INSERT INTO agent_feeds VALUES('red',pg_temp.id(30060),pg_temp.id(30000));
INSERT INTO agent_action_revisions VALUES('red',pg_temp.id(30061),pg_temp.id(30062),pg_temp.id(30063));
SELECT FROM agent_start_step('red',pg_temp.id(30010),pg_temp.id(30080),2,
  'tool_call','wire',NULL,pg_temp.id(30064),'{}');
INSERT INTO agent_tool_dispatches VALUES('red',pg_temp.id(30010),pg_temp.id(30011),1,
  pg_temp.id(30061),pg_temp.id(30062));
INSERT INTO agent_decisions(id,organization,run_id,root_run_id,version,kind,asked_by,
  asked_by_refs,subject_ref,answered_by_role,timeline_ref,status)
  VALUES(pg_temp.id(30070),'red',pg_temp.id(30000),pg_temp.id(30000),pg_temp.id(30071),
  'question','lead',ARRAY[pg_temp.id(30003)],pg_temp.id(30072),'owner',pg_temp.id(30073),'open');
COMMIT;
-- The destination accepts a committed dispatch before cancellation. Keep
-- its receipt outside the worker's transaction and deny the worker writes.
BEGIN;
SELECT agent_use_organization('red');
SELECT action_ref AS payment_action,revision AS payment_revision
 FROM agent_tool_dispatches WHERE run_id=pg_temp.id(30010) AND sequence=1
\gset
SET LOCAL ROLE fixture_migrator;
CREATE TABLE fixture_payments(action_ref uuid, revision uuid, receipt_id uuid, body_ref uuid);
INSERT INTO fixture_payments VALUES(:'payment_action',:'payment_revision',pg_temp.id(30065),pg_temp.id(30067));
GRANT SELECT ON fixture_payments TO fixture_writer;
COMMIT;
BEGIN;
SELECT agent_use_organization('red');
CREATE FUNCTION pg_temp.control(member integer,v integer,op text,verdict text,generation bigint)
RETURNS agent_runs LANGUAGE sql AS $$
  WITH change AS (SELECT ROW('red',pg_temp.id(member),pg_temp.id(v),op,pg_temp.id(30090))::agent_control_request AS request)
  SELECT agent_control_run(request,ROW(pg_current_xact_id(),
    ROW('red','lee',NULL,'{}')::agent_respondent,request,verdict,pg_temp.id(30091)),
    pg_temp.id(30080),generation,pg_temp.id(v+2),pg_temp.id(v+3)) FROM change
$$;
SELECT pg_temp.reject($q$SELECT pg_temp.control(30000,30002,'cancel','allow',2)$q$,'55000');
SELECT pg_temp.reject($q$SELECT pg_temp.control(30010,30012,'cancel','deny',2)$q$,'42501');
SELECT pg_temp.reject($q$SELECT pg_temp.control(30010,30012,'cancel','allow',1)$q$,'55000');
SELECT pg_temp.reject($q$INSERT INTO agent_tool_dispatches VALUES('red',pg_temp.id(30010),
  pg_temp.id(30011),1,pg_temp.id(30061),pg_temp.id(30062))$q$,'55000');
SELECT pg_temp.verify((pg_temp.control(30010,30012,'cancel','allow',2)).status='finished',
  'cancel executing helper');
SELECT FROM pg_temp.control(30020,30022,'cancel','allow',2);
SELECT FROM pg_temp.control(30030,30032,'cancel','allow',2);
SAVEPOINT before_lead;
SELECT FROM pg_temp.control(30000,30002,'cancel','allow',2);
ROLLBACK TO before_lead;
SELECT pg_temp.verify((SELECT status='open' FROM agent_decisions WHERE id=pg_temp.id(30070))
  AND NOT EXISTS(SELECT FROM agent_audit WHERE id=pg_temp.id(30005)), 'rollback preserves question and removes audit');
SELECT FROM pg_temp.control(30000,30002,'cancel','allow',2);
COMMIT;
RESET ROLE;

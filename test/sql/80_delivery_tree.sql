GRANT SELECT (organization,id,status,caused_by_run) ON agent_topic_messages TO agent_runtime;
BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
INSERT INTO agent_sessions(organization,id,created_by)
  SELECT 'red',pg_temp.id(n),'lee' FROM unnest(ARRAY[80001,80002,80003]) n;
INSERT INTO agent_run_trees(organization,root_run_id,generation)
  VALUES('red',pg_temp.id(80000),0);
INSERT INTO agent_runs(organization,id,session_id,agent_ref,agent_name,definition_version,
  run_version,root_run_id,depth,agent_path,agent_refs,status,started_by,started_by_roles,
  limits,mode,driver)
VALUES('red',pg_temp.id(80000),pg_temp.id(80001),pg_temp.id(80004),'origin','v1',
  pg_temp.id(80005),pg_temp.id(80000),0,'origin',ARRAY[pg_temp.id(80004)],'finished','lee',ARRAY['member'],
  '{"depth":1,"concurrent_agents":2,"budget":"source-budget"}','explicit','automatic');
SELECT agent_lock_publication('red','release','origin');
SELECT agent_save_ordered_publication('red','release','origin',NULL,pg_temp.id(80010),
  'v1',NULL,pg_temp.id(80011),pg_temp.id(80004),pg_temp.id(80000),
  ARRAY[ROW(pg_temp.id(80012),pg_temp.id(80013),pg_temp.id(80002),pg_temp.id(80014))::agent_ordered_delivery,
        ROW(pg_temp.id(80022),pg_temp.id(80023),pg_temp.id(80003),pg_temp.id(80024))::agent_ordered_delivery]);
COMMIT;
BEGIN;
SET LOCAL ROLE agent_runtime;
SELECT agent_use_runtime_scope();
SELECT agent_claim_tree('red',pg_temp.id(80000),pg_temp.id(80006),9007199254740993);
CREATE FUNCTION pg_temp.proposal(n integer, session_number integer)
RETURNS agent_delivery_start LANGUAGE sql AS $$
  SELECT ROW(pg_current_xact_id(),true,pg_temp.id(80006),'red',pg_temp.id(80010),
    pg_temp.id(n+2),pg_temp.id(n+3),pg_temp.id(session_number),pg_temp.id(n+5),pg_temp.id(n+6),
    'v2','child','other',ARRAY['admin'],'{"budget":"unrelated"}','explicit')::agent_delivery_start
$$;
SELECT pg_temp.reject('SELECT agent_start_delivery(pg_temp.proposal(80010,80002))','55000');
SELECT pg_temp.reject('SELECT agent_start_delivery(pg_temp.proposal(80010,80002),0)','55000');
SELECT pg_temp.verify(agent_start_delivery(pg_temp.proposal(80010,80002),1)=pg_temp.id(80015),
  'a current owner can dispatch after publisher completion');
SELECT pg_temp.verify((SELECT root_run_id=pg_temp.id(80000) AND parent_run_id=pg_temp.id(80000)
  AND depth=1 AND agent_path='origin/child' AND agent_refs=ARRAY[pg_temp.id(80004),pg_temp.id(80013)]
  AND started_by='lee' AND started_by_roles=ARRAY['member'] AND limits->>'budget'='source-budget'
  FROM agent_runs WHERE id=pg_temp.id(80015)) AND (SELECT root_run_id=pg_temp.id(80000)
  FROM agent_wakeups WHERE target_id=pg_temp.id(80015)), 'inherit tree, actor, depth, runnable wake and budget');
UPDATE agent_runs SET limits=jsonb_set(limits,'{depth}','0') WHERE id=pg_temp.id(80000);
SELECT pg_temp.verify(agent_start_delivery(pg_temp.proposal(80020,80003),1) IS NULL,'deny root-only descendant');
SELECT pg_temp.verify((SELECT status='refused' AND run_id IS NULL FROM agent_deliveries WHERE id=pg_temp.id(80022))
  AND (SELECT disposition='depth_limit' FROM agent_input_processing WHERE session_id=pg_temp.id(80003))
  AND (SELECT disposition='depth_limit' FROM agent_wakeups WHERE target_id=pg_temp.id(80022))
  AND NOT EXISTS(SELECT FROM agent_runs WHERE id=pg_temp.id(80025))
  AND NOT EXISTS(SELECT FROM agent_run_trees WHERE root_run_id IN (pg_temp.id(80015),pg_temp.id(80025))),
  'persist refusal without orphan runs or independent budgets');
SET CONSTRAINTS ALL IMMEDIATE;
ROLLBACK;

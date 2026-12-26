SET ROLE fixture_migrator;
SELECT pg_temp.verify((SELECT array_agg(version) FROM agent_schema_version)=ARRAY[31],
  'workflow definition history version');
SELECT pg_temp.verify(row_security_active('agent_definitions') AND row_security_active('agent_definition_pins')
  AND row_security_active('agent_definition_transitions') AND row_security_active('agent_definition_receipts')
  AND row_security_active('agent_definition_reviews'),'all history tables enforce scoped reads on their owner');
GRANT SELECT,INSERT,UPDATE,DELETE,TRUNCATE ON agent_definitions,agent_definition_pins,
  agent_definition_transitions,agent_definition_receipts,agent_definition_reviews TO fixture_writer;
RESET ROLE;
SET ROLE fixture_writer;
BEGIN;
SELECT agent_use_organization('red');
INSERT INTO agent_sessions(organization,id,created_by,input_order) VALUES('red',pg_temp.id(20001),'lee','shared');
INSERT INTO agent_run_trees(organization,root_run_id,owner,generation,lease_until)
  SELECT organization,pg_temp.id(20000),pg_temp.id(401),2,lease_until FROM agent_run_trees
    WHERE organization='red' AND root_run_id=pg_temp.id(8200);
INSERT INTO agent_runs(organization,id,session_id,agent_ref,agent_name,definition_version,
    run_version,root_run_id,depth,agent_path,agent_refs,status,started_by,started_by_roles,limits,mode,driver)
  SELECT organization,pg_temp.id(20000),pg_temp.id(20001),pg_temp.id(20003),'writer','original',
    pg_temp.id(20002),pg_temp.id(20000),0,'writer',ARRAY[pg_temp.id(20003)],'running',started_by,started_by_roles,
    limits,mode,driver FROM agent_runs WHERE organization='red' AND id=pg_temp.id(8200);
INSERT INTO agent_feeds(organization,id,root_run_id) VALUES('red',pg_temp.id(20004),pg_temp.id(20000));
INSERT INTO agent_definitions VALUES('red',pg_temp.id(20003),'original',pg_temp.id(20005)),
  ('red',pg_temp.id(20003),'updated',pg_temp.id(20006));
SELECT pg_temp.reject($q$INSERT INTO agent_definitions VALUES
  ('red',pg_temp.id(20003),'original',pg_temp.id(20006))$q$,'23505');
SELECT pg_temp.reject($q$INSERT INTO agent_definition_pins VALUES
  ('red',pg_temp.id(20000),pg_temp.id(20002),pg_temp.id(20003),'original')$q$,'55000');
-- Isolate an ordinary pause before opening the later approval fixture.
-- The public API fixture checks authority and decoding. Here the transaction
-- holds the pinned row and exercises the storage transition under its lease.
SAVEPOINT historical_resume;
UPDATE agent_runs SET status='waiting',run_version=pg_temp.id(20040)
  WHERE organization='red' AND id=pg_temp.id(20000);
SELECT pg_temp.reject($q$SELECT agent_resume_member('red',pg_temp.id(20000),
  pg_temp.id(401),2,pg_temp.id(20002),pg_temp.id(20041))$q$,'55000');
SELECT pg_temp.verify((SELECT status='waiting' AND definition_version='original'
  AND run_version=pg_temp.id(20040) FROM agent_runs WHERE id=pg_temp.id(20000)),
  'stale resume leaves the pause unchanged');
SELECT pg_temp.verify((SELECT r.status='running' AND r.definition_version=p.definition_version
  AND r.agent_ref=p.agent_ref AND r.run_version=pg_temp.id(20041)
  AND p.definition_version='original'
  FROM agent_resume_member('red',pg_temp.id(20000),pg_temp.id(401),2,
    pg_temp.id(20040),pg_temp.id(20041)) r
  JOIN agent_definition_pins p ON p.organization=r.organization AND p.run_id=r.id
   AND p.run_version=pg_temp.id(20040)),
  'resume advances the run while retaining its historical definition');
SELECT pg_temp.reject($q$SELECT agent_resume_member('red',pg_temp.id(20000),
  pg_temp.id(401),2,pg_temp.id(20040),pg_temp.id(20042))$q$,'55000');
ROLLBACK TO SAVEPOINT historical_resume;
\echo Verified original workflow definition on resume and stale replay rejection
SELECT FROM agent_start_step('red',pg_temp.id(20000),pg_temp.id(401),2,'workflow_step',NULL,
  '["review",null]',pg_temp.id(20007),'{}');
COMMIT;

BEGIN;
SELECT agent_use_organization('red');
SELECT FROM agent_finish_step('red',pg_temp.id(20000),pg_temp.id(401),2,1,pg_temp.id(20008),'{}','{}','{}','{}');
SELECT FROM agent_open_decision('red',pg_temp.id(20000),pg_temp.id(401),2,
  pg_temp.id(20002),pg_temp.id(20009),ROW(pg_temp.id(20010),pg_temp.id(20011),'approval',
  NULL,pg_temp.id(20012),pg_temp.id(20013),pg_temp.id(20014),pg_temp.id(20015),
  'reviewer',NULL,NULL,'lee',pg_temp.id(20016))::agent_decision_proposal,'{}',
  ROW(pg_temp.id(20017),pg_temp.id(20004),'creator',NULL)::agent_opening_event);
SELECT pg_temp.reject($q$INSERT INTO agent_definition_pins VALUES
  ('red',pg_temp.id(20000),pg_temp.id(20009),pg_temp.id(20003),'updated')$q$,'55000');
SELECT pg_temp.verify((SELECT definition_version='original' AND run_version=pg_temp.id(20009)
  FROM agent_definition_pins WHERE run_id=pg_temp.id(20000)), 'opening a decision pins the registered version');
UPDATE agent_runs SET status='waiting' WHERE id=pg_temp.id(20000);
COMMIT;

CREATE FUNCTION pg_temp.transition(event_id integer, target text, accepted boolean, result uuid)
RETURNS void LANGUAGE sql AS $$
  INSERT INTO agent_definition_transitions(organization,id,run_id,original_version,
    target_agent_ref,target_definition_version,resulting_version,actor,agent_refs,authority_ref,
    mapping_ref,valid,validation_ref)
    VALUES('red',pg_temp.id(event_id),pg_temp.id(20000),pg_temp.id(20009),pg_temp.id(20003),
      target,result,'sam',ARRAY[pg_temp.id(20018)],pg_temp.id(20019),pg_temp.id(20020),accepted,pg_temp.id(20021))
$$;

BEGIN;
SELECT agent_use_organization('red');
SELECT pg_temp.reject($q$SELECT pg_temp.transition(20022,'absent',false,NULL)$q$,'23503');
SELECT pg_temp.transition(20022,'updated',false,NULL);
SELECT pg_temp.reject($q$SELECT pg_temp.transition(20028,'original',true,pg_temp.id(20009))$q$,'55000');
SELECT pg_temp.reject($q$INSERT INTO agent_definition_transitions
  (organization,id,run_id,original_version,target_agent_ref,target_definition_version,
    actor,agent_refs,authority_ref,mapping_ref,valid,validation_ref)
  SELECT organization,pg_temp.id(20028),run_id,original_version,target_agent_ref,target_definition_version,
    NULL,agent_refs,authority_ref,mapping_ref,valid,validation_ref FROM agent_definition_transitions
    WHERE id=pg_temp.id(20022)$q$,'23502');
SELECT pg_temp.reject($q$SELECT pg_temp.transition(20023,'updated',false,pg_temp.id(20024))$q$,'23514');
SELECT pg_temp.reject($q$SELECT pg_temp.transition(20023,'updated',true,pg_temp.id(20024))$q$,'23503');
SELECT pg_temp.verify((SELECT definition_version='original' AND status='waiting'
  FROM agent_runs WHERE id=pg_temp.id(20000)),'validation alone does not migrate the run');
COMMIT;

BEGIN;
SELECT agent_use_organization('red');
-- Losing a transaction after linking a receipt preserves the original pause.
UPDATE agent_runs SET definition_version='updated',run_version=pg_temp.id(20024)
  WHERE organization='red' AND id=pg_temp.id(20000);
SELECT pg_temp.transition(20023,'updated',true,pg_temp.id(20024));
INSERT INTO agent_definition_receipts VALUES
  ('red',pg_temp.id(20023),pg_temp.id(20000),pg_temp.id(20001),1,'["new",null]');
ROLLBACK;

BEGIN;
SELECT agent_use_organization('red');
SELECT pg_temp.verify((SELECT definition_version='original' AND run_version=pg_temp.id(20009)
    FROM agent_runs WHERE id=pg_temp.id(20000))
  AND NOT EXISTS(SELECT FROM agent_definition_pins WHERE run_version=pg_temp.id(20024))
  AND NOT EXISTS(SELECT FROM agent_definition_transitions WHERE id=pg_temp.id(20023))
  AND NOT EXISTS(SELECT FROM agent_definition_receipts WHERE transition_id=pg_temp.id(20023)),
  'aborted migration left no links or version change');
-- Simulate the authorized writer after validation. The storage layer
-- cannot decide which version to run or which approvals still apply.
UPDATE agent_runs SET definition_version='updated',run_version=pg_temp.id(20024)
  WHERE organization='red' AND id=pg_temp.id(20000) AND status='waiting' AND run_version=pg_temp.id(20009);
SELECT pg_temp.verify((SELECT definition_version='updated' FROM agent_definition_pins
  WHERE run_id=pg_temp.id(20000) AND run_version=pg_temp.id(20024)), 'migration pins the target version');
SELECT pg_temp.reject($q$SELECT pg_temp.transition(20023,'original',true,pg_temp.id(20024))$q$,'23503');
SELECT pg_temp.transition(20023,'updated',true,pg_temp.id(20024));
SELECT pg_temp.reject($q$INSERT INTO agent_definition_receipts VALUES
  ('red',pg_temp.id(20023),pg_temp.id(20000),pg_temp.id(20001),2,'["new",null]')$q$,'55000');
SELECT pg_temp.reject($q$INSERT INTO agent_definition_receipts VALUES
  ('red',pg_temp.id(20023),pg_temp.id(20000),pg_temp.id(19001),4,'["new",null]')$q$,'55000');
INSERT INTO agent_definition_receipts VALUES
  ('red',pg_temp.id(20023),pg_temp.id(20000),pg_temp.id(20001),1,'["new",null]');
SELECT pg_temp.reject($q$INSERT INTO agent_definition_reviews VALUES
  ('red',pg_temp.id(20023),pg_temp.id(20000),pg_temp.id(210),1,pg_temp.id(20025))$q$,'23503');
INSERT INTO agent_definition_reviews VALUES
  ('red',pg_temp.id(20023),pg_temp.id(20000),pg_temp.id(20010),1,pg_temp.id(20025));
COMMIT;
RESET ROLE;

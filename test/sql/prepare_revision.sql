SET ROLE fixture_writer;
BEGIN;
SELECT agent_use_organization('red');
SELECT FROM agent_finish_step('red',pg_temp.id(44000),pg_temp.id(403),3,4,pg_temp.id(44204),'{}','{}','{}','{}');
SELECT FROM agent_start_step('red',pg_temp.id(44000),pg_temp.id(403),3,'workflow_step',NULL,
  '["writer/round-2"]',pg_temp.id(44400),'{}');
COMMIT;
BEGIN;
SELECT agent_use_organization('red');
SELECT pg_temp.reject($q$SELECT pg_temp.launch(pg_temp.revision(44401,44204,'["writer/round-2",null]'),true,3)$q$,'55000');
SELECT FROM agent_record_processing('red',pg_temp.id(44101),1,'started');
CREATE TEMP TABLE stale_revision AS SELECT ROW(pg_current_xact_id(),true,pg_temp.id(44403),pg_temp.revision(44401,44204,'["writer/round-2",null]'))::agent_revision_grant AS proof;
COMMIT;
BEGIN;
SELECT agent_use_organization('red');
SELECT pg_temp.reject($q$SELECT agent_start_writer_revision(pg_temp.revision(44401,44204,'["writer/round-2",null]'),pg_temp.id(403),3,pg_temp.id(44002),
  (SELECT proof FROM stale_revision))$q$,'42501');
SELECT pg_temp.reject($q$SELECT pg_temp.launch(pg_temp.revision(44401,44204,'["writer/round-2",null]'),false,3)$q$,'42501');
SELECT pg_temp.reject($q$SELECT agent_start_writer_revision(pg_temp.revision(44401,44204,'["writer/round-2",null]'),pg_temp.id(403),3,pg_temp.id(44002),
  ROW(pg_current_xact_id(),true,pg_temp.id(44403),pg_temp.revision(44405,44204,'["writer/round-2",null]'))::agent_revision_grant)$q$,'42501');
SAVEPOINT already_handled;
SELECT FROM agent_record_processing('red',pg_temp.id(44101),2,'started');
SELECT pg_temp.reject($q$SELECT pg_temp.launch(pg_temp.revision(44401,44204,'["writer/round-2",null]'),true,3)$q$,'55000');
ROLLBACK TO already_handled;
SELECT pg_temp.reject($q$SELECT pg_temp.launch(pg_temp.revision(44401,44204,'["writer/round-2",null]'),true,2)$q$,'55000');
SELECT pg_temp.reject($q$SELECT pg_temp.launch(pg_temp.revision(44401,44104,'["writer/round-2",null]'),true,3)$q$,'55000');
SELECT FROM pg_temp.launch(pg_temp.revision(44401,44204,'["writer/round-2",null]'),true,3);
ROLLBACK;
BEGIN;
SELECT agent_use_organization('red');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_writer_revisions)
  AND NOT EXISTS(SELECT FROM agent_runs WHERE id=pg_temp.id(44401))
  AND NOT EXISTS(SELECT FROM agent_input_processing WHERE session_id=pg_temp.id(44101) AND accepted_position=2),
  'rolled back child and processing');
COMMIT;

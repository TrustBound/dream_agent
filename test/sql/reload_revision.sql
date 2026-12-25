SET ROLE fixture_writer;
BEGIN;
SELECT agent_use_organization('blue');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_writer_revisions),'isolate writer revision');
COMMIT;
BEGIN;
SELECT agent_use_organization('red');
UPDATE agent_run_trees SET generation=generation+1 WHERE organization='red' AND root_run_id=pg_temp.id(44000);
COMMIT;
BEGIN;
SELECT agent_use_organization('red');
SELECT pg_temp.reject($q$SELECT pg_temp.launch(pg_temp.revision(44401,44204,'["writer/round-2",null]'),true,3)$q$,'55000');
SELECT pg_temp.reject($q$SELECT pg_temp.launch(pg_temp.revision(44401,44204,'["writer/round-2",null]'),false,4)$q$,'42501');
SELECT pg_temp.reject($q$SELECT pg_temp.launch(pg_temp.revision(44405,44204,'["writer/round-2",null]'),true,4)$q$,'55000');
SELECT pg_temp.reject($q$SELECT pg_temp.launch(pg_temp.revision(44401,44204,'["other",null]'),true,4)$q$,'55000');
SELECT pg_temp.verify((pg_temp.launch(pg_temp.revision(44401,44204,'["writer/round-2",null]'),true,4)).child_id=pg_temp.id(44401),
  'recover exact writer after takeover');
SELECT pg_temp.verify((SELECT count(*)=1 FROM agent_writer_revisions)
  AND (SELECT count(*)=2 FROM agent_runs WHERE session_id=pg_temp.id(44101))
  AND (SELECT count(*)=1 FROM agent_runs r JOIN agent_steps s ON r.id=s.run_id AND r.organization=s.organization
    WHERE r.id=pg_temp.id(44401) AND r.session_id=pg_temp.id(44101) AND r.agent_ref=pg_temp.id(72)
      AND r.definition_version='measure-v1' AND r.parent_run_id=pg_temp.id(44000)
      AND s.kind='user_message' AND s.payload_ref=pg_temp.id(44204))
  AND (SELECT count(*)=1 FROM agent_input_processing WHERE session_id=pg_temp.id(44101)
    AND accepted_position=2 AND processing_position=2 AND disposition='started'),
  'one feedback input starts one new writer in the original session');
SELECT pg_temp.reject('DELETE FROM agent_writer_revisions','23514');
COMMIT;
\echo Verified writer session continuity, ordered processing, competing launches and takeover

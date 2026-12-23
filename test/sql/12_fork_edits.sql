SET ROLE fixture_migrator;
SELECT pg_temp.verify((SELECT array_agg(version) FROM agent_schema_version) = ARRAY[12],
                      'fork edits schema version');
RESET ROLE;
GRANT SELECT,INSERT,UPDATE,DELETE,TRUNCATE ON agent_fork_edits TO fixture_writer;
SET ROLE fixture_writer;
BEGIN;
SET LOCAL dream_agent.organization = 'red';

SELECT pg_temp.reject($q$SELECT agent_save_fork('red',pg_temp.id(1),2,pg_temp.id(5000),
  'lee',ARRAY[pg_temp.id(11)],'assistant_text',pg_temp.id(5001),pg_temp.id(5002))$q$,'23514');
SELECT pg_temp.reject($q$SELECT agent_save_fork('red',pg_temp.id(1),2,pg_temp.id(5000),
  'lee',ARRAY[pg_temp.id(11)],NULL,pg_temp.id(5001),pg_temp.id(5002))$q$,'23514');
SELECT pg_temp.reject($q$SELECT agent_save_fork('red',pg_temp.id(1),2,pg_temp.id(5000),
  '',ARRAY[pg_temp.id(11)],'tool_result',pg_temp.id(5001),pg_temp.id(5002))$q$,'23514');
SELECT pg_temp.reject($q$SELECT agent_save_fork('red',pg_temp.id(1),2,pg_temp.id(5000),
  'lee',ARRAY[pg_temp.id(10)],'tool_result',pg_temp.id(5001),pg_temp.id(5002))$q$,'P0002');
SELECT pg_temp.reject($q$SELECT agent_save_fork('red',pg_temp.id(600),1,pg_temp.id(5000),
  'lee',ARRAY[pg_temp.id(10)],'assistant_text',pg_temp.id(5001),pg_temp.id(5002))$q$,'23514');
SELECT pg_temp.verify(NOT EXISTS (SELECT FROM agent_sessions WHERE id=pg_temp.id(5000))
  AND NOT EXISTS (SELECT FROM agent_audit WHERE id=pg_temp.id(5002))
  AND NOT EXISTS (SELECT FROM agent_fork_edits),
  'wrong kind, missing source, unpaired body and unfinished step leave no branch or audit');

SELECT agent_save_fork('red',pg_temp.id(1),2,pg_temp.id(5000),'lee',
  ARRAY[pg_temp.id(10),pg_temp.id(11)],'tool_result',pg_temp.id(5001),pg_temp.id(5002));
COMMIT;
BEGIN;
SET LOCAL dream_agent.organization = 'red';
SELECT pg_temp.verify((SELECT array_agg(history_position) = ARRAY[1,2]::bigint[]
  FROM agent_load_history('red',pg_temp.id(5000),ARRAY[pg_temp.id(10),pg_temp.id(11)])),
  'branch ends at the edit');
SELECT pg_temp.verify((SELECT result_ref=pg_temp.id(5001) AND payload_ref=pg_temp.id(100)
  AND call_id='provider-id' AND workflow_key='lookup' AND source_session_id=pg_temp.id(1)
  AND source_run_id=pg_temp.id(11) AND source_sequence=2 AND definition_version='v1'
  FROM agent_load_history('red',pg_temp.id(5000),ARRAY[pg_temp.id(11)])),
  'edit changes only projected tool result');
SELECT pg_temp.verify((SELECT result_ref=pg_temp.id(101) FROM agent_load_source_facts(
  'red',pg_temp.id(5000),ARRAY[pg_temp.id(11)])),'original effect available for reconciliation');
SELECT pg_temp.verify((SELECT result_ref=pg_temp.id(101) FROM agent_load_history(
  'red',pg_temp.id(1),ARRAY[pg_temp.id(11)]) WHERE history_position=2),'source unchanged');
SELECT pg_temp.verify(NOT EXISTS (SELECT FROM agent_load_history(
  'red',pg_temp.id(5000),ARRAY[pg_temp.id(10)]) WHERE history_position=2),'revoked original hidden');
SELECT pg_temp.verify((SELECT a.actor='lee' AND a.actor=e.edited_by AND a.event='session.edited'
  AND a.detail_ref=e.body_ref AND a.run_id=pg_temp.id(11) AND e.history_position=2
  AND e.edit_kind='tool_result' AND a.target=e.fork_id::text
  FROM agent_audit a JOIN agent_fork_edits e ON a.organization=e.organization AND a.id=e.audit_id
  WHERE a.id=pg_temp.id(5002)),'authenticated editor and exact source recorded');
SELECT pg_temp.reject($q$UPDATE agent_fork_edits SET edited_by='other'$q$,'23514');
SELECT pg_temp.reject('DELETE FROM agent_fork_edits','23514');
SELECT pg_temp.reject('TRUNCATE agent_fork_edits CASCADE','23514');

SELECT pg_temp.reject($q$SELECT agent_save_fork('red',pg_temp.id(5000),2,pg_temp.id(5003),
  'kim',ARRAY[pg_temp.id(11)],'tool_result',pg_temp.id(5004),pg_temp.id(5002))$q$,'23505');
SELECT pg_temp.verify(NOT EXISTS (SELECT FROM agent_sessions WHERE id=pg_temp.id(5003)),
  'audit failure rolls back branch creation');
SELECT agent_save_fork('red',pg_temp.id(5000),2,pg_temp.id(5003),'kim',
  ARRAY[pg_temp.id(11)],NULL,NULL,pg_temp.id(5005));
SELECT pg_temp.verify((SELECT result_ref=pg_temp.id(5001) FROM agent_load_history(
  'red',pg_temp.id(5003),ARRAY[pg_temp.id(11)])),'plain branch inherits correction');
SELECT agent_save_fork('red',pg_temp.id(5003),2,pg_temp.id(5006),'sam',
  ARRAY[pg_temp.id(11)],'tool_result',pg_temp.id(5007),pg_temp.id(5008));
SELECT agent_save_fork('red',pg_temp.id(5006),2,pg_temp.id(5009),'pat',
  ARRAY[pg_temp.id(11)],NULL,NULL,pg_temp.id(5010));
SELECT pg_temp.verify((SELECT result_ref=pg_temp.id(5007) FROM agent_load_history(
  'red',pg_temp.id(5009),ARRAY[pg_temp.id(11)])),'nearest edit wins');
SELECT pg_temp.verify((SELECT result_ref=pg_temp.id(5001) FROM agent_load_history(
  'red',pg_temp.id(5003),ARRAY[pg_temp.id(11)])),'child edit keeps parent intact');
SELECT pg_temp.verify((SELECT result_ref=pg_temp.id(101) FROM agent_load_source_facts(
  'red',pg_temp.id(5009),ARRAY[pg_temp.id(11)])),'nested edits preserve canonical effect');

SELECT agent_save_fork('red',pg_temp.id(1),1,pg_temp.id(5011),'kim',
  ARRAY[pg_temp.id(10)],'assistant_text',pg_temp.id(5012),pg_temp.id(5013));
SELECT pg_temp.verify((SELECT result_ref=pg_temp.id(5012) FROM agent_load_history(
  'red',pg_temp.id(5011),ARRAY[pg_temp.id(10)])),'assistant edit replaces complete response');
COMMIT;

BEGIN;
SET LOCAL dream_agent.organization = 'red';
SELECT agent_start_step('red',pg_temp.id(4010),pg_temp.id(4021),2,
  'user_message',NULL,NULL,pg_temp.id(5020),'{}');
SELECT agent_start_step('red',pg_temp.id(4010),pg_temp.id(4021),2,
  'workflow_step',NULL,'stage',pg_temp.id(5021),'{}');
COMMIT;
BEGIN;
SET LOCAL dream_agent.organization = 'red';
SELECT agent_finish_step('red',pg_temp.id(4010),pg_temp.id(4021),2,1,pg_temp.id(5022),'{}','{}','{}','{}');
SELECT agent_finish_step('red',pg_temp.id(4010),pg_temp.id(4021),2,2,pg_temp.id(5023),'{}','{}','{}','{}');
SELECT agent_save_fork('red',pg_temp.id(4000),1,pg_temp.id(5024),'lee',
  ARRAY[pg_temp.id(4010)],'user_message',pg_temp.id(5025),pg_temp.id(5026));
SELECT pg_temp.verify((SELECT payload_ref=pg_temp.id(5025) AND result_ref=pg_temp.id(5022)
  FROM agent_load_history('red',pg_temp.id(5024),ARRAY[pg_temp.id(4010)])),
  'new input preserves the linked completion');
SELECT agent_save_fork('red',pg_temp.id(4000),2,pg_temp.id(5027),'sam',
  ARRAY[pg_temp.id(4010)],'stage_output',pg_temp.id(5028),pg_temp.id(5029));
SELECT pg_temp.verify((SELECT payload_ref=pg_temp.id(5021) AND result_ref=pg_temp.id(5028)
  AND workflow_key='stage' FROM agent_load_history('red',pg_temp.id(5027),ARRAY[pg_temp.id(4010)])
  WHERE history_position=2),'workflow edit retains its key and original input');
SELECT pg_temp.verify((SELECT array_agg(payload_ref ORDER BY history_position)=ARRAY[pg_temp.id(5020),pg_temp.id(5021)]
  AND array_agg(result_ref ORDER BY history_position)=ARRAY[pg_temp.id(5022),pg_temp.id(5023)]
  FROM agent_load_history('red',pg_temp.id(4000),ARRAY[pg_temp.id(4010)])),
  'edits to both sides leave all original bodies alone');
COMMIT;


BEGIN;
SET LOCAL dream_agent.organization = 'blue';
SELECT pg_temp.verify(NOT EXISTS (SELECT FROM agent_fork_edits)
  AND NOT EXISTS (SELECT FROM agent_load_history('red',pg_temp.id(5000),ARRAY[pg_temp.id(11)])),
  'edits scoped to the source organization');
COMMIT;
RESET ROLE;
\echo 'Verified fork edits, audit, rollback, inheritance, revocation and original effect links'

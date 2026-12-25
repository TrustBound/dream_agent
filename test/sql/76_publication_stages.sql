GRANT SELECT ON agent_publication_stages,agent_stage_messages TO agent_runtime;
GRANT SELECT,INSERT,UPDATE,DELETE ON agent_publication_stages,agent_stage_messages TO fixture_writer;
SET ROLE fixture_writer;
BEGIN;
SELECT agent_use_organization('red');
CREATE FUNCTION pg_temp.publish_stage(plan integer, generation bigint, proof xid8)
RETURNS uuid LANGUAGE sql AS $$
 SELECT agent_finish_publication_stage('red',pg_temp.id(69010),pg_temp.id(69013),generation,
   pg_temp.id(69012),'publish',pg_temp.id(plan),proof,pg_temp.id(78005),'stage-key',NULL,
   pg_temp.id(78004),'fixed',1,
   ARRAY[ROW(pg_temp.id(78006),pg_temp.id(33007),NULL,pg_temp.id(78007))::agent_ordered_delivery])
$$;
SELECT agent_start_publication_stage('red',pg_temp.id(69010),pg_temp.id(69013),1,
  pg_temp.id(69012),'publish',pg_temp.id(78001),pg_temp.id(78002),'orders','v1',pg_temp.id(78003));
SELECT pg_temp.reject($q$SELECT pg_temp.publish_stage(78001,1,pg_current_xact_id())$q$,'55000');
COMMIT;
RESET ROLE;
BEGIN;
SET LOCAL ROLE agent_runtime;
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_publication_stages),'unscoped runtime cannot read stage');
SELECT agent_use_runtime_scope();
SELECT pg_temp.verify(EXISTS(SELECT FROM agent_publication_stages WHERE proposed=pg_temp.id(78003)),
  'runtime completion guard can see a pending stage');
ROLLBACK;
SET ROLE fixture_writer;
BEGIN;
SELECT agent_use_organization('red');
SELECT pg_temp.reject($q$SELECT pg_temp.publish_stage(78001,2,pg_current_xact_id())$q$,'55000');
SELECT pg_temp.reject($q$SELECT pg_temp.publish_stage(78002,1,pg_current_xact_id())$q$,'55000');
SELECT pg_temp.reject($q$SELECT pg_temp.publish_stage(78001,1,NULL)$q$,'55000');
SELECT pg_temp.reject($q$SELECT agent_finish_step('red',pg_temp.id(69010),pg_temp.id(69013),1,
 (SELECT sequence FROM agent_publication_stages WHERE proposed=pg_temp.id(78003)),
 pg_temp.id(78002),'{}','{}','{}','{}')$q$,'55000');
SAVEPOINT first_try;
SELECT pg_temp.verify(pg_temp.publish_stage(78001,1,pg_current_xact_id())=pg_temp.id(78003),'publish the admitted message');
ROLLBACK TO first_try;
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_stage_messages)
 AND NOT EXISTS(SELECT FROM agent_topic_messages WHERE id=pg_temp.id(78003))
 AND NOT EXISTS(SELECT FROM agent_deliveries WHERE id=pg_temp.id(78006)),'rollback restores the unfinished step');
SELECT pg_temp.publish_stage(78001,1,pg_current_xact_id());
COMMIT;
BEGIN;
SELECT agent_use_organization('red');
SELECT pg_temp.reject($q$SELECT pg_temp.publish_stage(78001,1,pg_current_xact_id())$q$,'55000');
SELECT pg_temp.verify((SELECT count(*)=1 FROM agent_stage_messages m
 JOIN agent_steps s USING (organization,session_id,sequence)
 JOIN agent_topic_messages t ON t.organization=m.organization AND t.id=m.message_id
 JOIN agent_deliveries d ON d.message_id=t.id
 WHERE s.result_ref=pg_temp.id(78002) AND s.state='finished' AND t.id=pg_temp.id(78003)
 AND t.caused_by_run=pg_temp.id(69010) AND t.publisher_ref=pg_temp.id(69004)
 AND t.data_ref=pg_temp.id(78004) AND m.authority_ref=pg_temp.id(78005)),
 'recover the original input and accepted message after acknowledgement loss');
SELECT pg_temp.reject($q$DELETE FROM agent_stage_messages$q$,'23514');
COMMIT;
BEGIN;
SELECT agent_use_organization('blue');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_stage_messages)
 AND NOT EXISTS(SELECT FROM agent_publication_stages),'isolate publication history');
COMMIT;
RESET ROLE;
\echo Verified publication stage fencing, atomic fan-out and original input recovery

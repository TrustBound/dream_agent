SET ROLE fixture_migrator;
GRANT SELECT,INSERT,DELETE ON agent_completion_topics TO fixture_writer;
GRANT SELECT ON agent_completion_topics TO agent_runtime;
RESET ROLE;
BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
INSERT INTO agent_sessions(organization,id,created_by) VALUES('red',pg_temp.id(84001),'lee');
INSERT INTO agent_run_trees(organization,root_run_id,generation) VALUES('red',pg_temp.id(84000),0);
SELECT agent_claim_tree('red',pg_temp.id(84000),pg_temp.id(84010),9007199254740993);
INSERT INTO agent_runs(organization,id,session_id,agent_ref,agent_name,definition_version,
  run_version,root_run_id,depth,agent_path,agent_refs,status,started_by,started_by_roles,limits,mode,driver)
VALUES('red',pg_temp.id(84000),pg_temp.id(84001),pg_temp.id(84003),'producer','v1',
  pg_temp.id(84002),pg_temp.id(84000),0,'producer',ARRAY[pg_temp.id(84003)],'running','lee',ARRAY['member'],
  '{"depth":1,"concurrent_agents":2}','explicit','automatic');
INSERT INTO agent_feeds(organization,id,root_run_id) VALUES ('red',pg_temp.id(84004),pg_temp.id(84000));
SELECT agent_start_step('red',pg_temp.id(84000),pg_temp.id(84010),1,'run_finished',NULL,NULL,NULL,'{}');
CREATE FUNCTION pg_temp.finish_topic(permitted boolean) RETURNS agent_runs LANGUAGE sql AS $$
  SELECT agent_complete_with_topic(ROW('red',pg_temp.id(84000),pg_temp.id(84010),1,1,pg_temp.id(84005),
    '{}','{}','{}','{}')::agent_batch_finish,pg_temp.id(84002),pg_temp.id(84006),pg_temp.id(84004),
    pg_temp.id(84007),pg_temp.id(84008),
    ARRAY[ROW(pg_temp.id(84011),pg_temp.id(84012),NULL,pg_temp.id(84013))::agent_ordered_delivery],
    pg_current_xact_id(),pg_temp.id(84009),permitted)
$$;
COMMIT;
BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
SELECT pg_temp.reject('SELECT pg_temp.finish_topic(false)','42501');
UPDATE agent_runs SET limits=jsonb_set(limits,'{message_caps}','[{"unit":"no_publications"}]')
  WHERE id=pg_temp.id(84000);
SELECT pg_temp.verify((pg_temp.finish_topic(true)).status='finished','execution finished');
SELECT pg_temp.verify(EXISTS(SELECT FROM agent_message_refusals WHERE message_id=pg_temp.id(84007))
  AND NOT EXISTS(SELECT FROM agent_deliveries WHERE message_id=pg_temp.id(84007)), 'refusal without subscribers');
ROLLBACK;
BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_topic_messages WHERE id=pg_temp.id(84007))
  AND NOT EXISTS(SELECT FROM agent_feed_entries WHERE event_id=pg_temp.id(84007))
  AND NOT EXISTS(SELECT FROM agent_completion_topics WHERE run_id=pg_temp.id(84000)), 'rollback all completion facts');
SELECT pg_temp.verify((pg_temp.finish_topic(true)).status='finished','complete after rollback');
COMMIT;
BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
SELECT pg_temp.reject('SELECT pg_temp.finish_topic(true)','55000');
SELECT pg_temp.verify((SELECT count(*)=1 FROM agent_completion_topics c
  JOIN agent_feed_entries e USING(organization,event_id,run_id)
  JOIN agent_topic_messages m ON m.organization=c.organization AND m.id=c.event_id
  JOIN agent_steps s ON s.organization=c.organization AND s.run_id=c.run_id AND s.sequence=e.step_sequence
  JOIN agent_deliveries d ON d.organization=m.organization AND d.message_id=m.id
  WHERE c.run_id=pg_temp.id(84000) AND m.caused_by_run=c.run_id AND m.publisher_ref=pg_temp.id(84003)
    AND m.codec_version='v1' AND m.data_ref=s.result_ref AND e.payload_ref IS NULL AND e.event='run_finished'
    AND d.id=pg_temp.id(84011)), 'one protected result, event and delivery under the original producer');
SELECT pg_temp.verify(agent_publish_in_window('red',pg_temp.id(84003)::text,pg_temp.id(84000)::text,
  'fixed',3600000000000,pg_temp.id(84020),'v1',NULL,pg_temp.id(84021),pg_temp.id(84003),NULL,
  ARRAY[]::agent_ordered_delivery[])=pg_temp.id(84020),'named topic cannot reuse completion');
SELECT pg_temp.reject('DELETE FROM agent_completion_topics','23514');
SET LOCAL dream_agent.organization='blue';
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_completion_topics WHERE run_id=pg_temp.id(84000)),'tenant scope');
ROLLBACK;

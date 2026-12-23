GRANT SELECT, INSERT, UPDATE, DELETE, TRUNCATE ON
  agent_topic_messages, agent_deliveries, agent_subject_sessions TO fixture_writer;
SET ROLE fixture_migrator;
SELECT pg_temp.verify((SELECT array_agg(version) FROM agent_schema_version) = ARRAY[9],
                      'topic schema version');
RESET ROLE;

CREATE FUNCTION pg_temp.topic_run(tenant text, run_number integer, session_number integer,
  agent_number integer, message_number integer) RETURNS void LANGUAGE sql AS $$
  INSERT INTO agent_runs (organization, id, session_id, agent_ref, agent_name, definition_version,
    run_version, root_run_id, parent_run_id, depth, agent_path, agent_refs, status, started_by,
    started_by_roles, limits, mode, driver, caused_by_message)
  VALUES (tenant, pg_temp.id(run_number), pg_temp.id(session_number), pg_temp.id(agent_number),
    'subscriber','v1',pg_temp.id(2030),pg_temp.id(10),pg_temp.id(10),1,'parent/subscriber',
    ARRAY[pg_temp.id(70),pg_temp.id(agent_number)],'ready','lee',ARRAY['member'],'{}','explicit',
    'manual',pg_temp.id(message_number))
$$;

SET ROLE fixture_writer;
BEGIN;
SET LOCAL dream_agent.organization = 'red';
INSERT INTO agent_topic_messages (organization,id,topic,codec_version,message_key,subject,
  data_ref,publisher_ref,caused_by_run,status) VALUES
  ('red',pg_temp.id(2000),'incident','schema-1','opened','service',
    pg_temp.id(2001),pg_temp.id(2002),pg_temp.id(10),'accepted'),
  ('red',pg_temp.id(2003),'incident','schema-2','opened','service',
    pg_temp.id(2004),pg_temp.id(2002),NULL,'accepted'),
  ('red',pg_temp.id(2005),'incident','schema-1','other',NULL,
    pg_temp.id(2006),pg_temp.id(2002),NULL,'accepted'),
  ('red',pg_temp.id(2007),'incident','schema-1','refused',NULL,
    pg_temp.id(2008),pg_temp.id(2002),NULL,'refused');
INSERT INTO agent_subject_sessions (organization,agent_ref,subject,session_id) VALUES
  ('red',pg_temp.id(2010),'service',pg_temp.id(2)),
  ('red',pg_temp.id(2011),'service',pg_temp.id(1));
INSERT INTO agent_deliveries (organization,id,message_id,agent_ref,status,session_id) VALUES
  ('red',pg_temp.id(2020),pg_temp.id(2000),pg_temp.id(2010),'pending',pg_temp.id(2)),
  ('red',pg_temp.id(2021),pg_temp.id(2000),pg_temp.id(2011),'pending',NULL),
  ('red',pg_temp.id(2022),pg_temp.id(2003),pg_temp.id(2010),'pending',NULL),
  ('red',pg_temp.id(2023),pg_temp.id(2005),pg_temp.id(2010),'pending',NULL);
UPDATE agent_sessions SET active_agent = pg_temp.id(2010)
  WHERE organization = 'red' AND id = pg_temp.id(2);
COMMIT;

BEGIN;
SET LOCAL dream_agent.organization = 'red';
SELECT pg_temp.verify((SELECT array_agg(codec_version ORDER BY id)
  FROM agent_topic_messages WHERE organization = 'red' AND message_key = 'opened')
  = ARRAY['schema-1','schema-2'], 'the message key alone never merges separate publications');
SELECT pg_temp.verify((SELECT subject IS NULL AND session_id IS NULL FROM agent_deliveries
  WHERE organization = 'red' AND id = pg_temp.id(2023)), 'no invented subject or session');
SELECT pg_temp.verify(NOT EXISTS (SELECT FROM agent_feed_entries
  WHERE organization = 'red' AND event_id IN (pg_temp.id(2000),pg_temp.id(2020))),
  'a publication and a delivery do not manufacture feed entries');
SELECT pg_temp.reject($q$UPDATE agent_topic_messages SET codec_version = 'later'$q$, '23514');
SELECT pg_temp.reject('TRUNCATE agent_deliveries', '0A000');
SELECT pg_temp.reject('DELETE FROM agent_deliveries', '23514');
SELECT pg_temp.reject($q$INSERT INTO agent_subject_sessions VALUES
  ('red',pg_temp.id(2010),'service',pg_temp.id(1))$q$, '23505');
SELECT pg_temp.reject($q$INSERT INTO agent_deliveries (organization,id,message_id,agent_ref,status)
  VALUES ('red',pg_temp.id(2090),pg_temp.id(2000),pg_temp.id(2010),'pending')$q$, '23505');
SELECT pg_temp.reject($q$INSERT INTO agent_deliveries (organization,id,message_id,agent_ref,status)
  VALUES ('red',pg_temp.id(2090),pg_temp.id(2007),pg_temp.id(2011),'pending')$q$, '23503');
SELECT pg_temp.reject($q$INSERT INTO agent_deliveries (organization,id,message_id,agent_ref,status,subject)
  VALUES ('red',pg_temp.id(2090),pg_temp.id(2003),pg_temp.id(2011),'pending','wrong')$q$, '23514');
SELECT pg_temp.reject($q$UPDATE agent_deliveries SET session_id = pg_temp.id(2)
  WHERE id = pg_temp.id(2021)$q$, '23503');
SELECT pg_temp.reject($q$UPDATE agent_deliveries SET session_id = pg_temp.id(1)
  WHERE id = pg_temp.id(2020)$q$, '23514');
SELECT pg_temp.reject($q$UPDATE agent_deliveries SET subject = NULL, session_id = pg_temp.id(1)
  WHERE id = pg_temp.id(2022)$q$, '23514');
SELECT pg_temp.reject($q$UPDATE agent_deliveries SET status = 'started'
  WHERE id = pg_temp.id(2020)$q$, '23514');
SELECT pg_temp.reject($q$UPDATE agent_deliveries SET status = 'started', run_id = pg_temp.id(12)
  WHERE id = pg_temp.id(2020)$q$, '23503');
SELECT pg_temp.reject($q$UPDATE agent_runs SET caused_by_message = pg_temp.id(2000)
  WHERE id = pg_temp.id(12)$q$, '23514');

-- A dispatcher can lose its transaction after linking the run.
SAVEPOINT before_dispatch;
SELECT pg_temp.topic_run('red',2040,2,2010,2000);
UPDATE agent_deliveries SET status = 'started', run_id = pg_temp.id(2040)
  WHERE organization = 'red' AND id = pg_temp.id(2020);
ROLLBACK TO before_dispatch;
SELECT pg_temp.verify((SELECT status = 'pending' AND run_id IS NULL
  FROM agent_deliveries WHERE organization = 'red' AND id = pg_temp.id(2020))
  AND NOT EXISTS (SELECT FROM agent_runs WHERE organization = 'red' AND id = pg_temp.id(2040)),
  'dispatch rollback restores the pending delivery without an orphan run');

-- A delivery and run must agree in both directions, including at commit.
SELECT pg_temp.topic_run('red',2040,2,2010,2000);
SELECT pg_temp.reject('SET CONSTRAINTS agent_run_delivery IMMEDIATE', '23503');
SELECT pg_temp.reject($q$UPDATE agent_deliveries SET status = 'started',run_id = pg_temp.id(2040),
  session_id = pg_temp.id(2) WHERE id = pg_temp.id(2022)$q$, '23503');
SELECT pg_temp.reject($q$UPDATE agent_deliveries SET status = 'started',run_id = pg_temp.id(2040),
  session_id = pg_temp.id(1) WHERE id = pg_temp.id(2021)$q$, '23503');
UPDATE agent_deliveries SET status = 'started', run_id = pg_temp.id(2040)
  WHERE organization = 'red' AND id = pg_temp.id(2020);
SET CONSTRAINTS agent_run_delivery IMMEDIATE;
UPDATE agent_deliveries SET session_id = pg_temp.id(2)
  WHERE organization = 'red' AND id = pg_temp.id(2022);
UPDATE agent_deliveries SET status = 'refused'
  WHERE organization = 'red' AND id = pg_temp.id(2021);
UPDATE agent_sessions SET active_agent = pg_temp.id(2011)
  WHERE organization = 'red' AND id = pg_temp.id(2);
COMMIT;

BEGIN;
SET LOCAL dream_agent.organization = 'red';
SELECT pg_temp.verify((SELECT d.status = 'started' AND r.caused_by_message = m.id
  AND s.active_agent = pg_temp.id(2011) AND s.input_order = 'per_source'
  AND r.agent_ref = d.agent_ref AND m.caused_by_run = r.parent_run_id
  AND m.codec_version = 'schema-1' AND m.data_ref = pg_temp.id(2001)
  AND m.publisher_ref = pg_temp.id(2002) AND d.subject = 'service'
  FROM agent_deliveries d
  JOIN agent_topic_messages m ON (m.organization,m.id) = (d.organization,d.message_id)
  JOIN agent_runs r ON (r.organization,r.id) = (d.organization,d.run_id)
  JOIN agent_sessions s ON (s.organization,s.id) = (d.organization,d.session_id)
  WHERE d.organization = 'red' AND d.id = pg_temp.id(2020)),
  'a handoff keeps the original subscriber, linked run, cause and ordering');
SELECT pg_temp.verify((SELECT array_agg(session_id ORDER BY id)
  FROM agent_deliveries WHERE organization = 'red' AND subject = 'service'
    AND agent_ref = pg_temp.id(2010)) = ARRAY[pg_temp.id(2),pg_temp.id(2)],
  'a subscriber keeps the same session on later deliveries');
SELECT pg_temp.reject($q$UPDATE agent_deliveries SET status = 'pending', run_id = NULL
  WHERE id = pg_temp.id(2020)$q$, '23514');
SELECT pg_temp.reject($q$UPDATE agent_deliveries SET status = 'pending'
  WHERE id = pg_temp.id(2021)$q$, '23514');
SELECT pg_temp.reject($q$UPDATE agent_deliveries SET status = 'started',run_id = pg_temp.id(2040)
  WHERE id = pg_temp.id(2023)$q$, '23514');
COMMIT;

BEGIN;
SET LOCAL dream_agent.organization = 'blue';
SELECT pg_temp.verify(NOT EXISTS (SELECT FROM agent_topic_messages)
  AND NOT EXISTS (SELECT FROM agent_deliveries)
  AND NOT EXISTS (SELECT FROM agent_subject_sessions), 'no foreign topic state');
SELECT pg_temp.reject($q$INSERT INTO agent_topic_messages
  (organization,id,topic,codec_version,message_key,data_ref,publisher_ref,caused_by_run,status)
  VALUES ('blue',pg_temp.id(2091),'incident','v1','key',pg_temp.id(2092),
    pg_temp.id(2093),pg_temp.id(10),'accepted')$q$, '23503');
SELECT pg_temp.reject($q$INSERT INTO agent_subject_sessions VALUES
  ('blue',pg_temp.id(2010),'service',pg_temp.id(2))$q$, '23503');
SELECT pg_temp.reject($q$INSERT INTO agent_deliveries (organization,id,message_id,agent_ref,status)
  VALUES ('blue',pg_temp.id(2091),pg_temp.id(2000),pg_temp.id(2010),'pending')$q$, '23503');
INSERT INTO agent_subject_sessions VALUES ('blue',pg_temp.id(2010),'service',pg_temp.id(3));
INSERT INTO agent_topic_messages (organization,id,topic,codec_version,message_key,
  data_ref,publisher_ref,status) VALUES ('blue',pg_temp.id(2091),'incident','v1','key',
    pg_temp.id(2092),pg_temp.id(2093),'accepted');
SELECT pg_temp.reject($q$INSERT INTO agent_deliveries
  (organization,id,message_id,agent_ref,status,session_id)
  VALUES ('blue',pg_temp.id(2095),pg_temp.id(2091),pg_temp.id(2010),'pending',pg_temp.id(2))$q$, '23503');
COMMIT;
RESET ROLE;

BEGIN;
GRANT SELECT, INSERT ON agent_topic_messages, agent_deliveries, agent_subject_sessions TO agent_runtime;
SET LOCAL ROLE agent_runtime;
SET LOCAL dream_agent.scope = 'runtime';
SELECT pg_temp.verify((SELECT array_agg(organization ORDER BY organization)
  FROM agent_subject_sessions WHERE agent_ref = pg_temp.id(2010)) = ARRAY['blue','red'],
  'same subject and agent can have independent tenant sessions');
SELECT pg_temp.reject($q$INSERT INTO agent_deliveries (organization,id,message_id,agent_ref,status)
  VALUES ('blue',pg_temp.id(2091),pg_temp.id(2000),pg_temp.id(2010),'pending')$q$, '23503');
ROLLBACK;
\echo 'Verified scoped topic messages, deliveries, subject sessions, handoffs and durable run links'

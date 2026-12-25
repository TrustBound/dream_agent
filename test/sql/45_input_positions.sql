SET ROLE fixture_migrator;
GRANT SELECT, INSERT, UPDATE, DELETE ON agent_session_inputs, agent_input_processing TO fixture_writer;
RESET ROLE;
BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
SELECT pg_temp.verify((agent_accept_input('red',pg_temp.id(31002),pg_temp.id(35001),pg_temp.id(35003))).accepted_position=1,
  'first acceptance on a per-source session');
SELECT pg_temp.verify((agent_accept_input('red',pg_temp.id(31002),pg_temp.id(35002),pg_temp.id(35003))).accepted_position=2,
  'distinct sources may use the same item identity');
SELECT pg_temp.verify((agent_accept_input('red',pg_temp.id(31002),pg_temp.id(35001),pg_temp.id(35004))).accepted_position=3,
  'second item on first source');
SELECT pg_temp.verify((agent_record_processing('red',pg_temp.id(31002),2,'started')).processing_position=1,
  'processing records interleaving separately');
UPDATE agent_sessions SET active_agent=pg_temp.id(35005) WHERE id=pg_temp.id(31002);
UPDATE agent_sessions SET active_agent=pg_temp.id(31004) WHERE id=pg_temp.id(31002);
SELECT pg_temp.verify((agent_record_processing('red',pg_temp.id(31002),1,'started')).processing_position=2,
  'handoff preserves processing history');
SELECT pg_temp.reject($q$SELECT agent_record_processing('red',pg_temp.id(31002),2,'skipped')$q$,'55000');
SELECT pg_temp.reject($q$SELECT agent_record_processing('red',pg_temp.id(31000),2,'started')$q$,'55000');
SELECT pg_temp.reject('DELETE FROM agent_session_inputs','23514');
SELECT pg_temp.reject('UPDATE agent_input_processing SET disposition=''changed''','23514');
SAVEPOINT exhausted;
INSERT INTO agent_session_inputs VALUES ('red',pg_temp.id(31002),pg_temp.id(35002),pg_temp.id(35006),9223372036854775807);
INSERT INTO agent_input_processing VALUES ('red',pg_temp.id(31002),9223372036854775807,9223372036854775807,'started');
SELECT pg_temp.reject($q$SELECT agent_accept_input('red',pg_temp.id(31002),pg_temp.id(35001),pg_temp.id(35007))$q$,'22003');
SELECT pg_temp.reject($q$SELECT agent_record_processing('red',pg_temp.id(31002),3,'started')$q$,'22003');
SELECT pg_temp.verify((agent_accept_input('red',pg_temp.id(31002),pg_temp.id(35002),pg_temp.id(35003))).accepted_position=2
  AND (agent_record_processing('red',pg_temp.id(31002),1,'started')).processing_position=2,
  'existing receipts still resolve when both counters are exhausted');
SELECT pg_temp.verify((SELECT count(*)=4 FROM agent_session_inputs) AND (SELECT count(*)=3 FROM agent_input_processing),
  'no input or processing row on overflow');
ROLLBACK TO exhausted;
SELECT agent_use_organization('blue');
SELECT pg_temp.reject($q$SELECT agent_accept_input('red',pg_temp.id(31002),pg_temp.id(35001),pg_temp.id(35003))$q$,'55000');
SELECT pg_temp.reject($q$SELECT agent_record_processing('red',pg_temp.id(31002),1,'started')$q$,'55000');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_session_inputs) AND NOT EXISTS(SELECT FROM agent_input_processing),
  'foreign organization cannot inspect positions');
COMMIT;

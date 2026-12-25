BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
INSERT INTO agent_content_bodies VALUES ('red',pg_temp.id(70000),'receipt'),
  ('red',pg_temp.id(70001),'checkpoint'),('red',pg_temp.id(70002),'copy'),
  ('red',pg_temp.id(70003),'unaffected');
INSERT INTO agent_content_sources VALUES ('red',pg_temp.id(70001),pg_temp.id(70000)),
  ('red',pg_temp.id(70002),pg_temp.id(70001));
SELECT agent_finish_step('red',pg_temp.id(69010),pg_temp.id(69013),1,1,pg_temp.id(70000),'{}','{}','{}','{}');
CREATE TEMP TABLE ledger AS SELECT ARRAY(
  SELECT s FROM agent_steps s WHERE run_id=pg_temp.id(69010) ORDER BY sequence) AS history;
SAVEPOINT snapshot;
DELETE FROM agent_content_bodies WHERE reference=pg_temp.id(70000);
SELECT pg_temp.verify(NOT agent_content_available('red',pg_temp.id(70002)),'invalidate a transitive copy');
ROLLBACK TO snapshot;
SELECT pg_temp.verify(agent_content_available('red',pg_temp.id(70002)),'snapshot predates removal');
SELECT pg_temp.reject($q$SELECT agent_restore_removal(ROW('blue',pg_temp.id(70000),now()))$q$,'55000');
SELECT agent_restore_removal(ROW('red',pg_temp.id(70000),now()));
SELECT agent_restore_removal(ROW('red',pg_temp.id(70000),now()));
SELECT agent_restore_removal(ROW('red',pg_temp.id(70004),now()));
SELECT pg_temp.reject($q$INSERT INTO agent_content_bodies VALUES ('red',pg_temp.id(70004),'late')$q$,'23505');
SELECT pg_temp.verify(NOT agent_content_available('red',pg_temp.id(70000))
  AND NOT agent_content_available('red',pg_temp.id(70002))
  AND agent_content_available('red',pg_temp.id(70003))
  AND NOT agent_content_available('blue',pg_temp.id(70003)),
  'apply removals before serving content and retain independent inputs');
SELECT pg_temp.reject($q$SELECT agent_prune_checkpoint('red',pg_temp.id(69010),pg_temp.id(70001),
  history[1:1]) FROM ledger$q$,'55000');
SELECT pg_temp.reject($q$SELECT agent_prune_checkpoint('red',pg_temp.id(69010),pg_temp.id(70002),
  history) FROM ledger$q$,'55000');
SELECT pg_temp.verify(EXISTS(SELECT FROM agent_content_bodies WHERE reference=pg_temp.id(70001)),
  'retain checkpoint if the journal or its source links are incomplete');
SELECT agent_prune_checkpoint('red',pg_temp.id(69010),pg_temp.id(70001),history) FROM ledger;
SELECT agent_check_restored_history('red',pg_temp.id(69010),history) FROM ledger;
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_content_bodies WHERE reference=pg_temp.id(70001))
  AND (SELECT state='finished' AND result_ref=pg_temp.id(70000)
    FROM agent_steps JOIN agent_action_attempts USING(organization,session_id,run_id,sequence)
    WHERE attempt_id=pg_temp.id(69061)), 'removed receipt cannot reopen a completed refund');
ROLLBACK;

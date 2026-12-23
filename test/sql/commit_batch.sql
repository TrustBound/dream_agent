SET ROLE agent_runtime;
DO $test$
DECLARE
  starts agent_steps[];
  finishes agent_steps[];
BEGIN
  CALL agent_commit_journal(pg_temp.queued_starts(), pg_temp.queued_finishes(), starts, finishes);
  PERFORM pg_temp.verify(cardinality(starts) = 2 AND cardinality(finishes) = 3
    AND starts[1].session_id = pg_temp.id(3000) AND starts[1].sequence = 3
    AND starts[2].session_id = pg_temp.id(3001) AND starts[2].sequence = 2
    AND finishes[1].run_id = pg_temp.id(3010) AND finishes[1].sequence = 2
    AND finishes[2].run_id = pg_temp.id(3020) AND finishes[2].sequence = 1
    AND finishes[3].run_id = pg_temp.id(3011) AND finishes[3].sequence = 1,
    'mixed committed receipts match sender order');
  PERFORM pg_temp.verify(NOT EXISTS (SELECT FROM agent_steps), 'no runtime access after flush');
END
$test$;

SET ROLE fixture_writer;
BEGIN;
SET LOCAL dream_agent.organization = 'red';
SELECT pg_temp.verify((SELECT array_agg(event_id ORDER BY position) FROM agent_feed_entries
  WHERE feed_id = pg_temp.id(3040)) = ARRAY[pg_temp.id(3602),pg_temp.id(3702),
  pg_temp.id(3600),pg_temp.id(3700)],'combined feed matches finish and event order');
SELECT pg_temp.verify((SELECT array_agg(source_sequence ORDER BY history_position)
  FROM agent_load_history('red',pg_temp.id(3000),ARRAY[pg_temp.id(3010)])) = ARRAY[2,3]::bigint[],
  'only lead steps in lead history');
SELECT pg_temp.verify((SELECT state = 'finished' AND result_ref = pg_temp.id(3300)
  FROM agent_load_history('red',pg_temp.id(3000),ARRAY[pg_temp.id(3011)])), 'only child result');
SELECT pg_temp.verify((SELECT array_agg(attempt_id ORDER BY sequence) FROM agent_billable_attempts
  WHERE session_id = pg_temp.id(3000)) = ARRAY[pg_temp.id(3100),pg_temp.id(3102),pg_temp.id(3103)],
  'dispatches track the correct new steps');
SELECT pg_temp.verify((SELECT array_agg(sequence ORDER BY attempt_id) FROM agent_usage
  WHERE session_id = pg_temp.id(3000)) = ARRAY[1,2]::bigint[], 'usage bound to the committed attempts');
SELECT pg_temp.reject($q$SELECT agent_flush_journal('{}',
  ARRAY[pg_temp.batch_finish('red',3010,1,2,3102,3040)])$q$,'55000');
COMMIT;

BEGIN;
SET LOCAL dream_agent.organization = 'blue';
SELECT pg_temp.verify((SELECT array_agg(position ORDER BY position) FROM agent_feed_entries
  WHERE feed_id = pg_temp.id(3040)) = ARRAY[1,2]::bigint[], 'separate tenant feed with same id');
SELECT pg_temp.verify((SELECT array_agg(state ORDER BY sequence) FROM agent_steps
  WHERE session_id IN (pg_temp.id(3000),pg_temp.id(3001))) = ARRAY['finished','started'],
  'blue sees its own finish and new start on the reused connection');
SELECT pg_temp.verify((SELECT result_ref = pg_temp.id(3301) AND payload_ref = pg_temp.id(3201)
  FROM agent_steps WHERE session_id = pg_temp.id(3001) AND sequence = 1),
  'new owner completed the previous dispatch without changing it');
COMMIT;
RESET ROLE;
\echo 'Verified committed batch receipts, session and feed order, tenant isolation and durable evidence'

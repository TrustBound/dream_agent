-- Reconstruct on a fresh connection, with no listener or process state.
SET ROLE fixture_writer;
SET dream_agent.organization='red';
BEGIN;
SELECT pg_temp.verify((SELECT driver='manual' AND status='ready' AND run_version=pg_temp.id(9232)
     FROM agent_load_driver('red',pg_temp.id(9200)))
   AND (SELECT state='finished' AND result_ref=pg_temp.id(9216) FROM agent_steps WHERE run_id=pg_temp.id(9200))
   AND (SELECT disposition='consumed' AND claimed_generation=3 FROM agent_wakeups WHERE trigger_id=pg_temp.id(9230)),
  'a manual question becomes ready at its original step and still needs explicit advance');
SELECT pg_temp.verify((SELECT driver='automatic' AND status='waiting' AND run_version=pg_temp.id(9523)
     FROM agent_load_driver('red',pg_temp.id(9500)))
   AND (SELECT result_ref=pg_temp.id(9517) FROM agent_steps WHERE run_id=pg_temp.id(9500)),
  'a separate wait survives a denial and reconnect');
SELECT pg_temp.verify((SELECT (snapshot).driver='automatic' AND (snapshot).status='waiting'
    AND cardinality(candidates)=1 AND (candidates[1]).trigger_id=pg_temp.id(9339)
    FROM agent_recovery_sources('red',pg_temp.id(9300))),
  'only the second answer is pending after reconnect');
-- Two queued starts cannot run while this session is waiting. Commit their
-- acceptance before handling the separate wake for the original question.
SELECT agent_accept_input('red',pg_temp.id(9301),pg_temp.id(89051),pg_temp.id(89052));
SELECT agent_accept_input('red',pg_temp.id(9301),pg_temp.id(89051),pg_temp.id(89053));
COMMIT;
BEGIN;
SELECT pg_temp.verify((agent_take_decision_answer('red',pg_temp.id(9300),pg_temp.id(402),3,
    pg_temp.id(9336),pg_temp.id(9340),pg_temp.id(9339),true)).id=pg_temp.id(9331),
  'the automatic driver receives the committed second answer');
COMMIT;

BEGIN;
SELECT pg_temp.verify(agent_take_decision_answer('red',pg_temp.id(9300),pg_temp.id(402),3,
    pg_temp.id(9336),pg_temp.id(9340),pg_temp.id(9339),true) IS NULL,
  'redelivery after a lost commit acknowledgement cannot repeat the transition');
SELECT pg_temp.verify((SELECT (snapshot).status='running' AND (snapshot).driver='automatic'
    AND (snapshot).run_version=pg_temp.id(9340) AND cardinality(candidates)=0
    FROM agent_recovery_sources('red',pg_temp.id(9300)))
  AND (SELECT array_agg(result_ref ORDER BY sequence)=ARRAY[NULL,pg_temp.id(9337)]::uuid[]
      AND bool_and(state='finished') FROM agent_steps WHERE run_id=pg_temp.id(9300))
  AND (SELECT count(*)=2 FROM agent_feed_entries WHERE run_id=pg_temp.id(9300) AND event='decision.closed'),
  'one transition on the final resolution preserves the two original results and events');
UPDATE agent_wakeups SET disposition='ready' WHERE trigger_id=pg_temp.id(9339);
SELECT pg_temp.verify(agent_take_decision_answer('red',pg_temp.id(9300),pg_temp.id(402),3,
    pg_temp.id(9340),pg_temp.id(9341),pg_temp.id(9339),true) IS NULL,
  'even a requeued trigger cannot deliver a finished decision twice');
ROLLBACK;
RESET dream_agent.organization;
RESET ROLE;
\echo Verified committed answer consumption after takeover, manual and automatic drivers and duplicate wake-ups

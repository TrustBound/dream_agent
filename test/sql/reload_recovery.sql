SET ROLE fixture_writer;
BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY;
SET LOCAL dream_agent.organization='red';
SELECT pg_temp.verify((SELECT (snapshot).status='waiting' AND (snapshot).run_version=pg_temp.id(8803)
    AND input_order='per_source' AND cardinality(candidates)=0
    AND (decisions[1]).id=pg_temp.id(8820) AND (decisions[1]).status='open'
    AND cardinality(pending_timers)=1 AND (pending_timers[1]).id=pg_temp.id(8824)
    FROM agent_recovery_sources('red',pg_temp.id(8800))),
    'rebuild a dormant wait with only its current timer');
SELECT pg_temp.verify((SELECT array_agg((step).sequence)=ARRAY[1,2,3]::bigint[]
    AND array_agg((step).state)=ARRAY['finished','started','started']
    FROM agent_recovery_journal('red',pg_temp.id(8800),pg_temp.id(8803))),
    'a fresh connection recovers the original positions and open effects');
SELECT pg_temp.verify((SELECT (step).result_ref=pg_temp.id(8811)
    FROM agent_recovery_journal('red',pg_temp.id(8800),pg_temp.id(8803))
    WHERE (step).sequence=1),'keep the committed result reference');
SELECT pg_temp.verify((SELECT attempts=ARRAY[pg_temp.id(8812)]
    AND (outstanding[1]).attempt_id=pg_temp.id(8812)
    AND (outstanding[1]).outstanding_amount IS NULL
    FROM agent_recovery_journal('red',pg_temp.id(8800),pg_temp.id(8803))
    WHERE (step).sequence=2),'preserve an outstanding charge of unknown size');
SELECT pg_temp.verify((SELECT (step).payload_ref=pg_temp.id(8813)
    AND (step).call_id='correlation' AND cardinality(attempts)=0
    FROM agent_recovery_journal('red',pg_temp.id(8800),pg_temp.id(8803))
    WHERE (step).sequence=3),'pending tool input remains distinct from provider correlation');
SELECT pg_temp.reject($q$SELECT FROM agent_recovery_journal('red',pg_temp.id(8800),
  pg_temp.id(8802))$q$,'55000');
SET LOCAL dream_agent.organization='blue';
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_recovery_sources('red',pg_temp.id(8800))),
  'a foreign reader sees no run snapshot');
SELECT pg_temp.reject($q$SELECT FROM agent_recovery_journal('red',pg_temp.id(8800),
  pg_temp.id(8803))$q$,'55000');
COMMIT;

BEGIN;
SET LOCAL dream_agent.organization='red';
SELECT FROM agent_enqueue_wakeup('red',
  ROW(pg_temp.id(8830),pg_temp.id(8800),'decision')::agent_work_target,pg_temp.id(8800),now());
SELECT FROM agent_enqueue_wakeup('red',
  ROW(pg_temp.id(8831),pg_temp.id(8800),'timer')::agent_work_target,pg_temp.id(8800),now());
UPDATE agent_wakeups SET disposition='consumed' WHERE trigger_id=pg_temp.id(8831);
SELECT pg_temp.verify((SELECT cardinality(candidates)=1 AND (candidates[1]).trigger_id=pg_temp.id(8830)
    AND (snapshot).status='waiting' FROM agent_recovery_sources('red',pg_temp.id(8800))),
  'discovery preserves a candidate without implicitly waking the run');
ROLLBACK;
RESET ROLE;
\echo 'Verified scoped journal recovery, dormant waits, version checks and outstanding exposure on reconnect'

SET ROLE fixture_writer;
BEGIN;
SET LOCAL dream_agent.organization='red';
UPDATE agent_run_trees SET generation=generation+1 WHERE organization='red' AND root_run_id=pg_temp.id(8900);
SELECT pg_temp.reject($q$SELECT agent_finish_crash('red',pg_temp.id(8910),pg_temp.id(401),3,
    pg_temp.id(8912),pg_temp.id(8913),'{}','{}','{}')$q$,'55000');
SELECT pg_temp.verify((SELECT status='finished' AND crash_count=1 AND outcome->>'reason'='crash_threshold_reached'
  FROM agent_finish_crash('red',pg_temp.id(8910),pg_temp.id(401),4,pg_temp.id(8912),
    pg_temp.id(8913),'{}','{}','{}')), 'finish the pending failure on the next owner');
SELECT pg_temp.verify((SELECT array_agg(state)=ARRAY['finished'] FROM agent_steps
    WHERE run_id=pg_temp.id(8910) AND kind='run_finished'),'finish exactly the committed terminal step');
SELECT FROM agent_record_process_exit('red',pg_temp.id(8900),pg_temp.id(401),4,
  pg_temp.id(8902),pg_temp.id(8920),'crashed');
SELECT agent_register_process('red',pg_temp.id(8900),pg_temp.id(401),4,
  pg_temp.id(8902),pg_temp.id(8926),2147483647);
SELECT FROM agent_record_process_exit('red',pg_temp.id(8900),pg_temp.id(401),4,
  pg_temp.id(8902),pg_temp.id(8926),'crashed');
SELECT pg_temp.verify((SELECT crash_count=2 AND status='running' FROM agent_runs WHERE id=pg_temp.id(8900)),
  'separate deaths can share an owner and leave the parent recoverable');
COMMIT;
RESET ROLE;
\echo 'Verified per-process crash accounting, clean exits, takeover and terminal failure recovery'

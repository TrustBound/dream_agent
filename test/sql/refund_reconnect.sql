-- No listener existed when the reviewer answered. Scan durable work on a new connection.
SELECT pg_temp.verify((SELECT (snapshot).status='waiting' AND cardinality(pending_timers)=0 AND cardinality(candidates)=1
 AND (candidates[1]).trigger_id=pg_temp.id(99636) AND (candidates[1]).cause='decision.closed'
 AND (candidates[1]).disposition='ready' FROM agent_recovery_sources('red',pg_temp.id(99600))),
 'only the accepted answer wakes the parked worker');
SELECT pg_temp.verify((agent_take_decision_answer('red',pg_temp.id(99600),pg_temp.id(99603),1,
 pg_temp.id(99643),pg_temp.id(99602),pg_temp.id(99636),true)).outcome='approved',
 'take the committed answer without a notification');
SELECT pg_temp.verify((SELECT disposition='consumed' FROM agent_wakeups WHERE trigger_id=pg_temp.id(99636))
 AND NOT EXISTS(SELECT FROM agent_action_attempts WHERE run_id=pg_temp.id(99600)),
 'resuming the decision must not itself dispatch payment');

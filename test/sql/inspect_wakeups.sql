BEGIN;
SET LOCAL ROLE fixture_writer;
SET LOCAL dream_agent.organization = 'listener-fixture';
WITH ready_work AS (:discovery)
SELECT (SELECT count(*) FROM agent_timers),
       (SELECT count(*) FROM agent_wakeups),
       (SELECT count(*) FROM ready_work),
       (SELECT count(*) FROM ready_work w JOIN agent_timers t
          ON w.organization=t.organization AND w.trigger_id=t.id AND w.accepted_at=t.fired_at
          WHERE w.cause='timer');
COMMIT;

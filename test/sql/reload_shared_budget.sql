BEGIN;
SET LOCAL ROLE fixture_writer;
SET LOCAL dream_agent.organization='red';
SELECT pg_temp.verify((SELECT count(*)=2 AND bool_and(attempt_id=pg_temp.id(41001)
  AND outstanding_amount=1250) FROM agent_exposure WHERE budget_id IN
  (pg_temp.id(41100),pg_temp.id(41101))), 'only the winning attempt reserved both budgets');
COMMIT;
\echo Verified shared reservations and reported spend overshoot

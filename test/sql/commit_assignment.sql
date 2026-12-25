BEGIN;
SELECT pg_temp.verify((pg_temp.save_transfer(pg_temp.transfer(),10125)).action='reassigned',
  'an authorized change advances the assignment');
SELECT pg_temp.verify((pg_temp.save_transfer(pg_temp.transfer(),10126)).refusal='changed',
  'an earlier screen cannot replace the new assignment');
COMMIT;
RESET dream_agent.organization;
RESET ROLE;

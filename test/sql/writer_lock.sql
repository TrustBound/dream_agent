-- A second connection will inspect the locks and the committed journal
-- while this transaction remains open. Do not acknowledge dispatch yet.
BEGIN;
SET LOCAL ROLE fixture_writer;
SET LOCAL dream_agent.organization = 'red';
SELECT sequence FROM agent_start_step('red', pg_temp.id(10), pg_temp.id(401), 2,
  'notice', NULL, NULL, pg_temp.id(420), '{}');

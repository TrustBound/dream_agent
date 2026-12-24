SET ROLE fixture_writer;
BEGIN;
SELECT agent_use_organization('blue');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_tree_releases),'release records are tenant scoped');
SELECT agent_use_organization('red');
SELECT pg_temp.verify((SELECT count(*)=1 FROM agent_tree_releases WHERE root_run_id=pg_temp.id(27000)
    AND owner_id=pg_temp.id(27080) AND generation=2)
  AND (SELECT owner IS NULL AND lease_until IS NULL AND generation=2 FROM agent_run_trees WHERE root_run_id=pg_temp.id(27000)),
  'a release does not advance generation');
SELECT pg_temp.verify((SELECT count(*)=2 AND bool_and(disposition='ready' AND claimed_generation IS NULL
  AND target_id IN (pg_temp.id(27010),pg_temp.id(27020))) FROM agent_wakeups WHERE root_run_id=pg_temp.id(27000)),
  'return the original trigger and newly runnable work only');
SELECT pg_temp.verify((SELECT state='finished' AND result_ref=pg_temp.id(27016) FROM agent_steps WHERE run_id=pg_temp.id(27010))
  AND (SELECT ending='drained' FROM agent_process_exits WHERE process_id=pg_temp.id(27015))
  AND (SELECT bool_and(crash_count=0) FROM agent_runs WHERE root_run_id=pg_temp.id(27000)),
  'a clean handoff retains committed work without inflating crashes');
SELECT pg_temp.reject($q$SELECT FROM agent_start_step('red',pg_temp.id(27010),pg_temp.id(27080),2,
  'model_call',NULL,NULL,NULL,'{}')$q$,'55000');
COMMIT;
RESET ROLE;
SET ROLE agent_runtime;
BEGIN;
SELECT agent_use_runtime_scope();
SELECT pg_temp.reject($q$SELECT FROM agent_release_tree('red',pg_temp.id(27000),pg_temp.id(27080),2,'{}')$q$,'55000');
SELECT pg_temp.reject($q$UPDATE agent_tree_releases SET generation=4$q$,'23514');
SELECT pg_temp.reject($q$UPDATE agent_runtime_admissions SET drain_authority=NULL,requested_at=NULL
  WHERE owner_id=pg_temp.id(27080)$q$,'23514');
-- Fixture for a new claim. Generation advancement is tested separately.
UPDATE agent_run_trees SET owner=pg_temp.id(27083),generation=3,
  lease_until=(SELECT lease_until FROM agent_run_trees WHERE root_run_id=pg_temp.id(8200))
  WHERE organization='red' AND root_run_id=pg_temp.id(27000);
SELECT pg_temp.reject($q$SELECT FROM agent_claim_wakeup('red',pg_temp.id(27000),pg_temp.id(27083),2,
    pg_temp.id(27100),pg_temp.id(27010))$q$,'55000');
SELECT pg_temp.reject($q$UPDATE agent_wakeups SET disposition='claimed',claimed_generation=2
    WHERE trigger_id=pg_temp.id(27100)$q$,'55000');
SAVEPOINT expired;
UPDATE agent_run_trees SET lease_until=clock_timestamp() WHERE root_run_id=pg_temp.id(27000);
SELECT pg_temp.reject($q$SELECT FROM agent_claim_wakeup('red',pg_temp.id(27000),pg_temp.id(27083),3,
    pg_temp.id(27101),pg_temp.id(27020))$q$,'55000');
SELECT pg_temp.reject($q$UPDATE agent_wakeups SET disposition='claimed',claimed_generation=3
    WHERE trigger_id=pg_temp.id(27101)$q$,'55000');
ROLLBACK TO SAVEPOINT expired;
SELECT pg_temp.verify((agent_claim_wakeup('red',pg_temp.id(27000),pg_temp.id(27083),3,
  pg_temp.id(27100),pg_temp.id(27010))).claimed_generation=3,'a new owner can reclaim the original wake-up');
SELECT pg_temp.reject($q$SELECT FROM agent_release_tree('red',pg_temp.id(27000),pg_temp.id(27080),2,'{}')$q$,'55000');
COMMIT;
RESET ROLE;
SET ROLE fixture_writer;
BEGIN;
SELECT agent_use_organization('red');
SELECT pg_temp.verify((SELECT count(*)=1 AND bool_and(result_ref=pg_temp.id(27016)) FROM agent_steps
  WHERE run_id=pg_temp.id(27010)),'the recovered child has a single committed model result');
SELECT agent_register_process('red',pg_temp.id(27010),pg_temp.id(27083),3,pg_temp.id(27012),pg_temp.id(27017),3);
SELECT FROM agent_record_process_exit('red',pg_temp.id(27010),pg_temp.id(27083),3,pg_temp.id(27012),pg_temp.id(27017),'crashed');
SELECT pg_temp.verify((SELECT crash_count=1 FROM agent_runs WHERE id=pg_temp.id(27010))
  AND (SELECT crash_count=0 FROM agent_runs WHERE id=pg_temp.id(27000)),
  'a subsequent unreleased crash is counted only against that member');
COMMIT;
RESET ROLE;
\echo Verified admission closure, rollback, clean tree release and independent crash accounting after takeover

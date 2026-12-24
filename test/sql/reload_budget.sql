-- A new backend takes ownership after the child dispatched. Live policy
-- subsequently changes both modes. The prior liabilities keep their terms.
SET ROLE fixture_writer;
BEGIN;
SET LOCAL dream_agent.organization = 'red';
UPDATE agent_run_trees SET owner=pg_temp.id(7430),generation=generation+1
  WHERE organization='red' AND root_run_id=pg_temp.id(7401)
    AND owner=pg_temp.id(401) AND generation=2;
UPDATE agent_budgets SET spend_mode='reported_spend'
  WHERE organization='red' AND id=pg_temp.id(7410);
UPDATE agent_budgets SET spend_mode='reservation'
  WHERE organization='red' AND id=pg_temp.id(7411);
COMMIT;

BEGIN;
SET LOCAL dream_agent.organization = 'red';
SELECT pg_temp.reject($q$SELECT agent_lock_worker('red',pg_temp.id(7403),
  pg_temp.id(401),2)$q$,'55000');
SELECT pg_temp.verify((SELECT status='waiting' FROM
  agent_lock_worker('red',pg_temp.id(7401),pg_temp.id(7430),3)), 'recover the parked lead');
SELECT pg_temp.verify((SELECT parent_run_id=pg_temp.id(7401) AND status='running' FROM
  agent_lock_worker('red',pg_temp.id(7403),pg_temp.id(7430),3)), 'recover the active child');
SELECT pg_temp.verify((SELECT array_agg(a.run_id ORDER BY a.run_id)
    = ARRAY[pg_temp.id(7401),pg_temp.id(7403)]
    AND bool_and((e.spend_mode='reservation' AND e.budget_scope='tree'
      AND e.cap_unit='microdollars' AND e.cap_amount=5000000 AND e.bound_amount=1250
      AND e.outstanding_amount=1250 AND e.settled_at IS NULL
      AND b.spend_mode='reported_spend') IS TRUE)
  FROM agent_exposure e JOIN agent_billable_attempts a USING (organization,attempt_id)
  JOIN agent_budgets b ON (b.organization,b.id)=(e.organization,e.budget_id)
  WHERE e.organization='red' AND e.budget_id=pg_temp.id(7410)),
  'lead and child keep the original tree reservation after takeover');
SELECT pg_temp.verify((SELECT a.run_id=pg_temp.id(7403) AND e.spend_mode='reported_spend'
    AND e.budget_scope='organization' AND e.cap_unit='credits' AND e.cap_amount=500
    AND e.conversion_version='credits-v1' AND e.price_version='catalog'
    AND e.outstanding_amount IS NULL AND e.settled_at IS NULL
    AND b.spend_mode='reservation'
  FROM agent_exposure e JOIN agent_billable_attempts a USING (organization,attempt_id)
  JOIN agent_budgets b ON (b.organization,b.id)=(e.organization,e.budget_id)
  WHERE e.organization='red' AND e.budget_id=pg_temp.id(7411)),
  'child keeps converted reported spend and unknown exposure after takeover');
COMMIT;
RESET ROLE;
\echo 'Verified lead and child spending modes across a new connection, takeover and changed live budgets'

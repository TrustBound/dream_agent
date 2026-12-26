-- Independent expected provider ledger. Local receipt IDs can vary on redelivery.
CREATE TEMP TABLE provider_ledger(member integer, attempt integer PRIMARY KEY, cost bigint);
INSERT INTO provider_ledger VALUES (98101,98301,500),(98100,98303,1250),(98200,98304,1250);
CREATE FUNCTION pg_temp.deliver(n integer, receipt integer, worker integer, generation bigint)
RETURNS agent_usage LANGUAGE sql AS $$
 SELECT agent_settle_charge('red',pg_temp.id(member),pg_temp.id(worker),generation,
   ROW(pg_temp.id(receipt),pg_temp.id(attempt),'receipt-'||attempt,10,2,0,0,1,0,cost,
       'catalog',NULL,NULL,NULL)::agent_charge) FROM provider_ledger WHERE attempt=n
$$;
BEGIN;
SELECT pg_temp.verify((SELECT count(*)=3 AND count(outstanding_amount)=1
   AND sum(outstanding_amount)=1250 AND count(settled_at)=0 FROM agent_exposure
   WHERE budget_id IN (pg_temp.id(98001),pg_temp.id(98002))),
   'one held reservation and two unreported calls');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_billable_attempts
  WHERE attempt_id IN (pg_temp.id(98302),pg_temp.id(98305))),
  'refused sibling and missing bound leave no dispatch');
SELECT FROM pg_temp.deliver(98303,98403,401,1);
SELECT FROM pg_temp.deliver(98304,98404,403,1);
SELECT pg_temp.reject('SELECT pg_temp.dispatch(98200,98306,98002,NULL,403,1)','23514');
SELECT pg_temp.verify((SELECT sum(cost_microdollars)=2500 AND sum(cost_microdollars)>max(cap_amount)
  FROM agent_exposure JOIN agent_usage USING(organization,attempt_id)
  WHERE budget_id=pg_temp.id(98002)), 'both concurrent reported calls count even above cap');
UPDATE agent_run_trees SET lease_until=clock_timestamp() WHERE root_run_id=pg_temp.id(98100);
SELECT FROM agent_claim_tree('red',pg_temp.id(98100),pg_temp.id(3032),9007199254740993);
COMMIT;
BEGIN;
SELECT pg_temp.reject('SELECT pg_temp.deliver(98301,98401,401,1)','55000');
SELECT pg_temp.verify((SELECT outstanding_amount=1250 AND settled_at IS NULL FROM agent_exposure
 WHERE attempt_id=pg_temp.id(98301)), 'unresolved work keeps its whole bound across takeover');
SELECT pg_temp.reject('SELECT pg_temp.dispatch(98102,98307,98001,750,3032,2)','23514');
SELECT FROM pg_temp.deliver(98301,98401,3032,2);
SELECT pg_temp.verify((pg_temp.deliver(98301,98402,3032,2)).id=pg_temp.id(98401),
 'duplicate delivery preserves the first receipt');
SELECT pg_temp.verify(NOT EXISTS(
  SELECT FROM provider_ledger p FULL JOIN (
    SELECT u.attempt_id,u.run_id,u.cost_microdollars FROM agent_usage u
    JOIN agent_exposure e USING(organization,attempt_id)
    WHERE e.budget_id IN (pg_temp.id(98001),pg_temp.id(98002))
  ) u ON u.attempt_id=pg_temp.id(p.attempt)
  WHERE p.attempt IS NULL OR u.attempt_id IS NULL OR u.run_id<>pg_temp.id(p.member)
     OR u.cost_microdollars IS DISTINCT FROM p.cost
 ), 'provider and runtime ledgers agree in both directions');
SELECT pg_temp.verify((SELECT count(*)=1 AND max(cap_amount)-sum(cost_microdollars)-sum(outstanding_amount)=750
 FROM agent_exposure JOIN agent_usage USING(organization,attempt_id)
 WHERE budget_id=pg_temp.id(98001)),'only the unspent portion becomes available');
-- Prove the calculated remainder is usable, without committing a synthetic send.
SAVEPOINT capacity_probe;
SELECT pg_temp.reject('SELECT pg_temp.dispatch(98102,98307,98001,751,3032,2)','23514');
SELECT pg_temp.verify(pg_temp.dispatch(98102,98307,98001,750,3032,2),'remaining capacity admits exactly the remainder');
ROLLBACK TO capacity_probe;
COMMIT;
RESET ROLE;
\echo Verified sibling and cross-root spending races against independent provider receipts

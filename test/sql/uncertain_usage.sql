BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
SELECT pg_temp.reject($q$SELECT pg_temp.settle(48020,1300,'credits-v2',3031,1)$q$,'55000');
SELECT pg_temp.reject($q$SELECT pg_temp.settle(48020,-1,'credits-v2',3032,2)$q$,'23514');
SELECT pg_temp.reject($q$SELECT pg_temp.settle(48020,1300,'other',3032,2)$q$,'23514');
SELECT pg_temp.reject($q$SELECT pg_temp.settle(48020,NULL,'credits-v2',3032,2)$q$,'23514');
SAVEPOINT interrupted;
SELECT FROM pg_temp.settle(48020,1300,'credits-v2',3032,2);
ROLLBACK TO interrupted;
SELECT pg_temp.verify((SELECT count(*)=2 AND count(settled_at)=0 AND count(outstanding_amount)=1
  AND sum(outstanding_amount)=1250 FROM agent_exposure WHERE attempt_id=pg_temp.id(48010))
  AND NOT EXISTS(SELECT FROM agent_usage WHERE attempt_id=pg_temp.id(48010)),
  'cancellation, transfer, rollback and invalid reports preserve reserved and unknown exposure');
COMMIT;

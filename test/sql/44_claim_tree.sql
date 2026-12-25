BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
UPDATE agent_run_trees SET lease_until=clock_timestamp() WHERE root_run_id=pg_temp.id(9000);
SELECT pg_temp.reject($q$SELECT agent_claim_tree('red',pg_temp.id(9000),NULL,1)$q$,'55000');
SELECT pg_temp.reject($q$SELECT agent_claim_tree('red',pg_temp.id(9010),pg_temp.id(9021),1)$q$,'55000');
SELECT pg_temp.reject($q$SELECT agent_claim_tree('red',pg_temp.id(9000),pg_temp.id(9021),0.1)$q$,'22023');
SELECT agent_use_organization('blue');
SELECT pg_temp.reject($q$SELECT agent_claim_tree('red',pg_temp.id(9000),pg_temp.id(9021),1)$q$,'55000');
SELECT agent_use_organization('red');
DO $test$
DECLARE
  claimed agent_run_trees;
  observed timestamptz := clock_timestamp();
BEGIN
  claimed := agent_claim_tree('red',pg_temp.id(9000),pg_temp.id(9021),9007199254740993);
  PERFORM pg_temp.verify(claimed.generation=4 AND claimed.owner=pg_temp.id(9021)
    AND claimed.lease_until BETWEEN agent_lease_expiry(observed,9007199254740993)
      AND agent_lease_expiry(clock_timestamp(),9007199254740993),'same server gets a fresh generation and exact expiry');
  PERFORM pg_temp.reject($q$SELECT agent_claim_tree('red',pg_temp.id(9000),pg_temp.id(9021),1)$q$,'55000');
  PERFORM pg_temp.reject($q$SELECT agent_lock_worker('red',pg_temp.id(9010),pg_temp.id(9021),3)$q$,'55000');
  PERFORM pg_temp.reject($q$SELECT agent_renew_tree('red',pg_temp.id(9000),pg_temp.id(9021),3,1)$q$,'55000');
  PERFORM pg_temp.verify((agent_lock_worker('red',pg_temp.id(9010),pg_temp.id(9021),4)).status='running',
    'the replacement can drive the active child');
  UPDATE agent_run_trees SET owner=NULL,lease_until=NULL,generation=9223372036854775806
    WHERE root_run_id=pg_temp.id(9000);
  claimed := agent_claim_tree('red',pg_temp.id(9000),pg_temp.id(9022),9007199254740993);
  PERFORM pg_temp.verify(claimed.generation=9223372036854775807,'released tree accepts the last bigint generation');
  UPDATE agent_run_trees SET lease_until=clock_timestamp()
    WHERE root_run_id=pg_temp.id(9000) RETURNING * INTO STRICT claimed;
  PERFORM pg_temp.reject($q$SELECT agent_claim_tree('red',pg_temp.id(9000),pg_temp.id(9023),1)$q$,'22003');
  PERFORM pg_temp.verify((SELECT t=claimed FROM agent_run_trees t WHERE root_run_id=pg_temp.id(9000)),
    'overflow preserves every field of the expired lease');
END
$test$;
ROLLBACK;

-- Two sessions, one lease. A waiting lead retains its active child.
SET ROLE fixture_writer;
SET dream_agent.organization='red';
BEGIN;
INSERT INTO agent_sessions(organization,id,created_by,input_order)
  SELECT 'red',pg_temp.id(n),'lee','shared' FROM unnest(ARRAY[9001,9011]) n;
INSERT INTO agent_run_trees(organization,root_run_id,generation)
  VALUES('red',pg_temp.id(9000),0);
INSERT INTO agent_runs(organization,id,session_id,agent_ref,agent_name,definition_version,
    run_version,root_run_id,parent_run_id,depth,agent_path,agent_refs,status,started_by,started_by_roles,
    limits,mode,driver)
  SELECT organization,pg_temp.id(n),pg_temp.id(n+1),agent_ref,agent_name,definition_version,
    pg_temp.id(n+2),pg_temp.id(9000),CASE n WHEN 9010 THEN pg_temp.id(9000) END,depth,agent_path,
    agent_refs,CASE n WHEN 9000 THEN 'waiting' ELSE 'running' END,started_by,started_by_roles,
    limits,mode,driver FROM agent_runs CROSS JOIN unnest(ARRAY[9000,9010]) n
    WHERE organization='red' AND id=pg_temp.id(n-800);
COMMIT;

-- No sleeping or worker wall clocks. Use the stored expiry and the database
-- clock to exercise renewal after lock acquisition.
BEGIN;
SET LOCAL TIME ZONE 'America/Los_Angeles';
SELECT pg_temp.verify(agent_lease_expiry('2026-03-08 00:00:00-08',86400000001)
    ='2026-03-09 01:00:00.000001-07'::timestamptz,
    'one elapsed day plus a microsecond stays exact over a daylight saving transition');
SELECT pg_temp.verify(agent_lease_expiry('2026-01-01 00:00:00+00',1)
    ='2026-01-01 00:00:00.000001+00'::timestamptz,'one microsecond is representable');
SELECT pg_temp.verify(agent_lease_expiry('294276-12-31 23:59:59.999998+00',1)
    ='294276-12-31 23:59:59.999999+00'::timestamptz,'the last finite expiry fits');
SELECT pg_temp.reject($q$SELECT agent_lease_expiry('294276-12-31 23:59:59.999999+00',1)$q$,'22023');
SELECT pg_temp.reject($q$SELECT agent_lease_expiry('infinity',1)$q$,'22023');
SELECT pg_temp.reject($q$SELECT agent_lease_expiry(NULL,1)$q$,'22023');
COMMIT;

CREATE FUNCTION pg_temp.renew(server integer, claim bigint, span numeric)
RETURNS agent_run_trees LANGUAGE sql AS $$
  SELECT agent_renew_tree('red',pg_temp.id(9000),pg_temp.id(server),claim,span)
$$;

CREATE FUNCTION pg_temp.invalid_spans(operation text) RETURNS void LANGUAGE plpgsql AS $$
DECLARE
  span numeric;
BEGIN
  FOREACH span IN ARRAY ARRAY[NULL::numeric,0,-1,1.5,'NaN','Infinity','-Infinity',
      10000000000000000000,1e60] LOOP
    PERFORM pg_temp.reject(format(operation,span),'22023');
  END LOOP;
END
$$;

BEGIN;
SELECT pg_temp.reject('SELECT pg_temp.renew(9021,0,1)','55000');
-- Supply a pre-existing live lease. Ownership acquisition is separate.
UPDATE agent_run_trees SET owner=pg_temp.id(9021),generation=3,
    lease_until=agent_lease_expiry(clock_timestamp(),9007199254740993)
  WHERE organization='red' AND root_run_id=pg_temp.id(9000);
COMMIT;
BEGIN;
SELECT FROM pg_temp.renew(9021,3,1);
ROLLBACK;

BEGIN;
DO $test$
DECLARE
  original agent_run_trees;
  observed timestamptz;
  renewed agent_run_trees;
BEGIN
  SELECT * INTO STRICT original FROM agent_run_trees
    WHERE organization='red' AND root_run_id=pg_temp.id(9000);
  PERFORM pg_temp.verify(original.lease_until>clock_timestamp(),'a rolled-back renewal does not replace the prior expiry');
  PERFORM pg_temp.invalid_spans('SELECT pg_temp.renew(9021,3,%L)');
  PERFORM pg_temp.reject('SELECT pg_temp.renew(9020,3,1)','55000');
  PERFORM pg_temp.reject('SELECT pg_temp.renew(9021,2,1)','55000');
  PERFORM pg_temp.reject('SELECT pg_temp.renew(9021,NULL,1)','55000');
  PERFORM pg_temp.reject('SELECT pg_temp.renew(NULL,3,1)','55000');
  PERFORM pg_temp.reject($q$SELECT agent_renew_tree('red',pg_temp.id(9010),pg_temp.id(9021),3,1)$q$,'55000');
  PERFORM pg_temp.verify((SELECT t=original FROM agent_run_trees t WHERE root_run_id=pg_temp.id(9000)),
    'rejected renewals leave every stored field unchanged');
  observed := clock_timestamp();
  renewed := pg_temp.renew(9021,3,9007199254740993);
  PERFORM pg_temp.verify(renewed.generation=original.generation AND renewed.owner=original.owner
    AND renewed.lease_until BETWEEN agent_lease_expiry(observed,9007199254740993)
        AND agent_lease_expiry(clock_timestamp(),9007199254740993)
    AND extract(epoch FROM (agent_lease_expiry(observed,9007199254740993)-observed))*1000000
        =9007199254740993,'renewal preserves the claim and an exact span beyond floating-point integer precision');
END
$test$;
SET LOCAL dream_agent.organization='blue';
SELECT pg_temp.reject('SELECT pg_temp.renew(9021,3,1)','55000');
SET LOCAL dream_agent.organization='red';
SELECT pg_temp.verify((agent_lock_worker('red',pg_temp.id(9010),pg_temp.id(9021),3)).status='running'
  AND (SELECT status='waiting' FROM agent_runs WHERE id=pg_temp.id(9000)),
  'one renewed ownership record covers an active child without waking its lead');
COMMIT;
BEGIN;
UPDATE agent_run_trees SET lease_until=clock_timestamp() WHERE root_run_id=pg_temp.id(9000);
SELECT pg_temp.reject('SELECT pg_temp.renew(9021,3,1)','55000');
ROLLBACK;
RESET dream_agent.organization;
RESET ROLE;
\echo Verified exact elapsed lease duration, renewal authority and shared ownership of a parked lead and active child

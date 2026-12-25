BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('blue');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_model_switches),'no cross-tenant switch disclosure');
COMMIT;
BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
UPDATE agent_run_trees SET lease_until=clock_timestamp() WHERE root_run_id=pg_temp.id(45000);
SELECT agent_claim_tree('red',pg_temp.id(45000),pg_temp.id(403),9007199254740993);
COMMIT;
BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
SELECT pg_temp.verify((SELECT count(*)=1 FROM agent_model_switches WHERE organization='red'
  AND run_id=pg_temp.id(45000) AND session_id=pg_temp.id(45001) AND sequence=1 AND run_version=pg_temp.id(45002)
  AND original_attempt=pg_temp.id(45010) AND original_provider='source' AND original_model='initial'
  AND destination_attempt=pg_temp.id(45011) AND destination_provider='replacement' AND destination_model='writer'
  AND owner_id=pg_temp.id(3031) AND generation=1 AND authority_ref=pg_temp.id(45022)
  AND request_ref=pg_temp.id(45021) AND failure_ref=pg_temp.id(45020)),'recover the exact original route on takeover');
SELECT pg_temp.verify((SELECT attempts=ARRAY[pg_temp.id(45010),pg_temp.id(45011)]
  AND cardinality(outstanding)=1 AND (outstanding[1]).attempt_id=pg_temp.id(45011)
  FROM agent_recovery_journal('red',pg_temp.id(45000),pg_temp.id(45002)) WHERE (step).sequence=1),
  'recover both attempts and destination exposure on the same model step');
SELECT pg_temp.reject($q$SELECT pg_temp.admit_route(pg_temp.route('initial',45012,1),3031,1)$q$,'55000');
SELECT pg_temp.reject($q$SELECT pg_temp.admit_route(pg_temp.route('initial',45011,1),403,2)$q$,'23505');
SELECT pg_temp.reject('DELETE FROM agent_model_switches','23514');
SELECT pg_temp.reject('UPDATE agent_model_switches SET generation=2','23514');
SELECT pg_temp.reject('TRUNCATE agent_model_switches','23514');
COMMIT;
\echo Verified fallback identity, atomic budget rejection, journal recovery and takeover

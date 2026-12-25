SET ROLE fixture_migrator;
SELECT pg_temp.verify(row_security_active('agent_model_switches'),'isolate model switches on table owner');
GRANT SELECT,INSERT,UPDATE,DELETE,TRUNCATE ON agent_model_switches TO fixture_writer;
GRANT SELECT ON agent_model_switches TO agent_runtime;
RESET ROLE;
BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
INSERT INTO agent_sessions(organization,id,created_by) VALUES('red',pg_temp.id(45001),'lee');
INSERT INTO agent_run_trees(organization,root_run_id,generation) VALUES('red',pg_temp.id(45000),0);
SELECT agent_claim_tree('red',pg_temp.id(45000),pg_temp.id(3031),9007199254740993);
INSERT INTO agent_runs(organization,id,session_id,agent_ref,agent_name,definition_version,
    run_version,root_run_id,depth,agent_path,agent_refs,status,started_by,started_by_roles,limits,mode,driver)
  SELECT organization,pg_temp.id(45000),pg_temp.id(45001),agent_ref,agent_name,definition_version,
    pg_temp.id(45002),pg_temp.id(45000),0,agent_path,agent_refs,'running',started_by,started_by_roles,
    limits,mode,driver FROM agent_runs WHERE organization='red' AND id=pg_temp.id(30000);
INSERT INTO agent_budgets(organization,id,scope,amount,unit,spend_mode)
 SELECT organization,pg_temp.id(45030),scope,amount,unit,spend_mode FROM agent_budgets WHERE id=pg_temp.id(41100);
SELECT FROM agent_start_step('red',pg_temp.id(45000),pg_temp.id(3031),1,'model_call',NULL,NULL,pg_temp.id(45004),
  ARRAY[ROW(pg_temp.id(45010),'source','initial')::agent_billable_dispatch]);
SELECT pg_temp.reject($q$SELECT pg_temp.admit_route(pg_temp.route('initial',45011,1),3031,1)$q$,'55000');
CREATE TEMP TABLE old_grant AS SELECT pg_temp.grant_route(pg_temp.route('initial',45011,1),true) AS proof;
COMMIT;
BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
SELECT pg_temp.reject($q$SELECT agent_start_fallback(pg_temp.route('initial',45011,1),pg_temp.id(3031),1,
  (SELECT proof FROM old_grant))$q$,'42501');
SELECT pg_temp.reject($q$SELECT agent_start_fallback(pg_temp.route('initial',45011,1),pg_temp.id(3031),1,
  pg_temp.grant_route(pg_temp.route('initial',45011,1),false))$q$,'42501');
SELECT pg_temp.reject($q$SELECT agent_start_fallback(pg_temp.route('initial',45011,1),pg_temp.id(3031),1,
  pg_temp.grant_route(pg_temp.route('initial',45012,1),true))$q$,'42501');
SELECT pg_temp.reject($q$SELECT pg_temp.admit_route(pg_temp.route('wrong',45011,1),3031,1)$q$,'55000');
SELECT pg_temp.reject($q$SELECT pg_temp.admit_route(pg_temp.route('initial',45011,2),3031,1)$q$,'55000');
SELECT pg_temp.reject($q$SELECT pg_temp.admit_route(pg_temp.route('initial',45011,1),3031,0)$q$,'55000');
SELECT pg_temp.reject($q$SELECT pg_temp.admit_route(pg_temp.route('initial',45010,1),3031,1)$q$,'23505');
SAVEPOINT changed;
UPDATE agent_runs SET run_version=pg_temp.id(45006) WHERE id=pg_temp.id(45000);
SELECT pg_temp.reject($q$SELECT pg_temp.admit_route(pg_temp.route('initial',45011,1),3031,1)$q$,'55000');
ROLLBACK TO changed;
SAVEPOINT closed;
SELECT FROM agent_finish_step('red',pg_temp.id(45000),pg_temp.id(3031),1,1,NULL,'{}','{}','{}','{}');
SELECT pg_temp.reject($q$SELECT pg_temp.admit_route(pg_temp.route('initial',45011,1),3031,1)$q$,'55000');
ROLLBACK TO closed;
SAVEPOINT unavailable;
SELECT agent_admit_budgets('red',pg_temp.id(45010),pg_temp.id(3031),1,'catalog',
  (pg_temp.grant_route(pg_temp.route('initial',45011,1),true)).charges);
SELECT pg_temp.reject($q$SELECT pg_temp.admit_route(pg_temp.route('initial',45011,1),3031,1)$q$,'23514');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_billable_attempts WHERE attempt_id=pg_temp.id(45011))
  AND NOT EXISTS(SELECT FROM agent_model_switches),'refused fallback leaves no billable attempt or switch');
ROLLBACK TO unavailable;
SELECT FROM pg_temp.admit_route(pg_temp.route('initial',45011,1),3031,1);
ROLLBACK;
BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_model_switches)
  AND NOT EXISTS(SELECT FROM agent_exposure WHERE attempt_id=pg_temp.id(45011))
  AND NOT EXISTS(SELECT FROM agent_billable_attempts WHERE attempt_id=pg_temp.id(45011)),
  'switch, destination attempt and reservation roll back together');
COMMIT;

BEGIN;
SET LOCAL ROLE fixture_migrator;
CREATE FUNCTION pg_temp.expire_fallback() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  UPDATE agent_run_trees SET lease_until='-infinity'
    WHERE organization=NEW.organization AND root_run_id=NEW.run_id;
  RETURN NEW;
END
$$;
CREATE TRIGGER expire_fallback AFTER INSERT ON agent_model_switches
  FOR EACH ROW EXECUTE FUNCTION pg_temp.expire_fallback();
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
SELECT pg_temp.reject($q$SELECT pg_temp.admit_route(pg_temp.route('initial',45011,1),3031,1)$q$,'55000');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_model_switches)
  AND NOT EXISTS(SELECT FROM agent_billable_attempts WHERE attempt_id=pg_temp.id(45011))
  AND NOT EXISTS(SELECT FROM agent_exposure WHERE attempt_id=pg_temp.id(45011)),
  'a lease lost during admission rolls back the whole fallback');
ROLLBACK;

GRANT SELECT,INSERT ON agent_retired_run_versions TO agent_runtime;
GRANT INSERT ON agent_wait_history TO agent_runtime;
-- The competing dispatcher and takeover fixture runs from check-storage.py
-- after all committed migrations. A missing owner cannot consume a wake.
BEGIN;
SET LOCAL ROLE agent_runtime;
SELECT agent_use_runtime_scope();
SELECT pg_temp.reject($q$SELECT agent_resume_delivery('red',pg_temp.id(79004),pg_temp.id(79021),
  pg_temp.id(79050),1,pg_temp.id(79022),pg_temp.id(79023))$q$,'55000');
ROLLBACK;

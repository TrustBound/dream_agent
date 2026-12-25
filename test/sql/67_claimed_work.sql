BEGIN;
SET LOCAL ROLE agent_runtime;
SELECT agent_use_runtime_scope();
SELECT pg_temp.reject($q$SELECT agent_lock_claimed_work(NULL,NULL)$q$,'55000');
ROLLBACK;

BEGIN;
SET LOCAL ROLE agent_runtime;
SELECT agent_use_runtime_scope();
SELECT pg_temp.reject($q$SELECT agent_claim_manual_step('red',pg_temp.id(89000),pg_temp.id(89010),0,
  pg_temp.id(89002),pg_temp.id(89200),pg_temp.id(89003),'v1')$q$,'55000');
SELECT pg_temp.verify(agent_claim_manual_step('red',pg_temp.id(89000),pg_temp.id(89010),1,
  pg_temp.id(89002),pg_temp.id(89200),pg_temp.id(89003),'v2') IS NULL,'reject changed definition');
SELECT pg_temp.verify(agent_claim_manual_step('red',pg_temp.id(89100),pg_temp.id(89110),1,
  pg_temp.id(89115),pg_temp.id(89200),pg_temp.id(89103),'v1') IS NULL,'automatic run rejects manual work');
SELECT pg_temp.verify((agent_claim_manual_step('red',pg_temp.id(89000),pg_temp.id(89010),1,
  pg_temp.id(89002),pg_temp.id(89200),pg_temp.id(89003),'v1')).status='running','manual start by caller');
SELECT pg_temp.verify(EXISTS(SELECT FROM agent_wakeups WHERE trigger_id=pg_temp.id(89002)
  AND disposition='consumed' AND claimed_generation=1),'initial wake consumed under the matching generation');
SELECT pg_temp.verify(agent_claim_manual_step('red',pg_temp.id(89000),pg_temp.id(89010),1,
  pg_temp.id(89002),pg_temp.id(89201),pg_temp.id(89003),'v1') IS NULL,'old version conflicts under current owner');
SELECT pg_temp.verify((agent_claim_manual_step('red',pg_temp.id(89000),pg_temp.id(89010),1,
  pg_temp.id(89200),pg_temp.id(89201),pg_temp.id(89003),'v1')).run_version=pg_temp.id(89201),
  'subsequent command uses the latest version');
ROLLBACK;

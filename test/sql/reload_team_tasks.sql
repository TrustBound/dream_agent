BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('blue');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_team_tasks)
  AND NOT EXISTS(SELECT FROM agent_team_members)
  AND NOT EXISTS(SELECT FROM agent_team_dependencies)
  AND NOT EXISTS(SELECT FROM agent_teams),'team isolation across tenants');
SELECT agent_use_organization('red');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_load_team_tasks('red',pg_temp.id(25100),pg_temp.id(25030))),
  'an unregistered sibling cannot read team tasks');
SELECT pg_temp.verify((SELECT count(*)=2 AND bool_and(status='pending' AND claimed_by IS NULL)
  FROM agent_team_tasks WHERE team_id=pg_temp.id(25100)),'rollback of provisional claim restores pending state');
SELECT pg_temp.reject($q$UPDATE agent_team_tasks SET status='completed',claimed_by=pg_temp.id(25020)$q$,'23514');
SELECT pg_temp.reject($q$DELETE FROM agent_team_dependencies$q$,'23514');
SELECT pg_temp.reject($q$UPDATE agent_team_members SET run_id=pg_temp.id(25030)$q$,'23514');
COMMIT;

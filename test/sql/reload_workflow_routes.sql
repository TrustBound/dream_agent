BEGIN;
SET LOCAL ROLE fixture_writer;
CREATE FUNCTION pg_temp.start_desk(slot text, agent integer, version text) RETURNS agent_steps LANGUAGE sql AS $$
  SELECT agent_start_workflow_child('red',pg_temp.id(23000),pg_temp.id(403),3,
    pg_temp.id(23002),'[["1"]]',slot,ROW(pg_temp.id(23200),pg_temp.id(23201),
      pg_temp.id(23202),pg_temp.id(agent),'support',version,'shared',pg_temp.id(23203))::agent_helper_start)
$$;
SELECT agent_use_organization('blue');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_workflow_routes),'private choice remains isolated');
SELECT agent_use_organization('red');
SELECT pg_temp.verify((SELECT r.classifier_id=pg_temp.id(23100) AND r.choice_ref=pg_temp.id(23104)
  AND r.target_ref=pg_temp.id(73) AND r.target_version='desk-v1'
  AND s.state='started' AND s.payload_ref=pg_temp.id(23008)
  FROM agent_workflow_routes r JOIN agent_steps s
    ON (s.organization,s.session_id,s.sequence)=(r.organization,r.parent_session,r.group_sequence)
  WHERE r.parent_id=pg_temp.id(23000)), 'read the committed selection before the first target admission');
SELECT pg_temp.reject($q$UPDATE agent_workflow_routes SET target_version='desk-v2'$q$,'23514');
SELECT pg_temp.reject($q$DELETE FROM agent_workflow_routes$q$,'23514');
SELECT pg_temp.reject($q$SELECT pg_temp.start_desk('[["1"],null]',73,'desk-v2')$q$,'55000');
SELECT pg_temp.reject($q$SELECT pg_temp.start_desk('[["1"],null]',74,'desk-v1')$q$,'55000');
SELECT pg_temp.reject($q$SELECT pg_temp.start_desk('[["1"],0]',73,'desk-v1')$q$,'55000');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_sessions WHERE id=pg_temp.id(23201)),
  'a conflicting deployment leaves no target session');
SELECT FROM pg_temp.start_desk('[["1"],null]',73,'desk-v1');
SELECT pg_temp.verify((SELECT definition_version='desk-v1' AND root_run_id=pg_temp.id(23000)
  FROM agent_runs WHERE id=pg_temp.id(23200)),'resume on the exact recorded definition under the new owner');
ROLLBACK;
\echo Verified committed route choice, rollback, version conflict and original target after takeover

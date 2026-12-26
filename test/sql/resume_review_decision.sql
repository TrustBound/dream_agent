BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
UPDATE agent_run_trees SET owner=pg_temp.id(403),generation=3 WHERE root_run_id=pg_temp.id(95200);
SELECT pg_temp.verify((SELECT count(*)=1 AND bool_and(d.status='open' AND s.state='started'
    AND s.workflow_key='["review/round-2/decision"]'
    AND convert_from(b.body,'UTF8')::jsonb='[["draft","cite evidence"],["revised draft","more evidence"]]'::jsonb)
  FROM agent_workflow_observations o JOIN agent_decisions d
    ON (d.organization,d.id,d.run_id)=(o.organization,o.decision_id,o.run_id)
  JOIN agent_steps s ON (s.organization,s.session_id,s.sequence)=(o.organization,o.session_id,o.sequence)
  JOIN agent_content_bodies b ON (b.organization,b.reference)=(d.organization,d.subject_ref)
  WHERE d.run_id=pg_temp.id(95200)), 'one keyed review decision with both draft and verdict pairs on restart');
-- A repeat admission must roll back the duplicate decision, history and version together.
SELECT pg_temp.reject($q$DO $dup$
BEGIN
  PERFORM agent_open_decision('red',pg_temp.id(95200),pg_temp.id(403),3,pg_temp.id(95204),pg_temp.id(95220),
    ROW(pg_temp.id(95221),pg_temp.id(95222),'question',NULL,pg_temp.id(95210),
      NULL,NULL,NULL,'editor',NULL,NULL,NULL,pg_temp.id(95223))::agent_decision_proposal,'{}',
    ROW(pg_temp.id(95224),pg_temp.id(95203),'lee',NULL)::agent_opening_event);
  PERFORM agent_start_workflow_observation('red',pg_temp.id(95200),pg_temp.id(403),3,pg_temp.id(95220),
    '["review/round-2/decision"]',pg_temp.id(95210),ROW('question',NULL,NULL,pg_temp.id(95221),NULL,NULL,NULL));
END
$dup$;$q$,'23505');
SELECT pg_temp.verify((SELECT count(*)=1 AND bool_and(status='open') FROM agent_decisions
  WHERE run_id=pg_temp.id(95200)),'the repeated question left no extra decision');
COMMIT;

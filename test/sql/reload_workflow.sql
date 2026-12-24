BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('blue');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_workflow_children WHERE parent_id=pg_temp.id(19000)),
  'another organization cannot obtain child IDs');
SELECT agent_use_organization('red');
SELECT pg_temp.verify((SELECT array_agg(w.child_id ORDER BY s.workflow_key)=ARRAY[pg_temp.id(19100),pg_temp.id(19200)]
    AND array_agg(s.state ORDER BY s.workflow_key)=ARRAY['started','finished']
    AND array_agg(s.result_ref ORDER BY s.workflow_key)=ARRAY[NULL,pg_temp.id(19204)]
    FROM agent_workflow_children w JOIN agent_steps s
      ON (s.organization,s.session_id,s.sequence)=(w.organization,w.parent_session,w.slot_sequence)
    WHERE w.organization='red' AND w.parent_id=pg_temp.id(19000) AND w.group_sequence=1),
  'rebuild preserves a pending admission and completed sibling');
SELECT pg_temp.reject($q$SELECT agent_start_step('red',pg_temp.id(19000),pg_temp.id(401),2,
  'workflow_step',NULL,'["late"]',pg_temp.id(19009),'{}')$q$,'55000');
SELECT pg_temp.reject($q$SELECT agent_start_workflow_child('red',pg_temp.id(19000),pg_temp.id(403),3,
  pg_temp.id(19002),'["research"]','["research",1]',ROW(pg_temp.id(19300),pg_temp.id(19301),
    pg_temp.id(19302),pg_temp.id(72),'researcher','v2','shared',pg_temp.id(19303))::agent_helper_start)$q$,'23505');
SELECT pg_temp.reject($q$SELECT agent_finish_workflow_child('red',pg_temp.id(19000),pg_temp.id(403),3,
  pg_temp.id(19002),'["research"]','["research",1]',pg_temp.id(19200),pg_temp.id(19205),2,
  '{}','{}','{}')$q$,'55000');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_runs WHERE id=pg_temp.id(19300)),
  'replay cannot start a replacement child under the same key');
ROLLBACK;
\echo Verified independent workflow receipts, stable positions, takeover and duplicate prevention after reconnect

BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
SELECT pg_temp.verify((SELECT count(*)=2 AND bool_and(c.root_run_id=p.id AND c.limits=p.limits)
    AND array_agg(c.id ORDER BY w.group_sequence)=ARRAY[pg_temp.id(22100),pg_temp.id(22200)]
    AND array_agg(c.definition_version ORDER BY w.group_sequence)=ARRAY['measure-v1','describe-v1']
    AND array_agg(s.workflow_key ORDER BY w.group_sequence)=ARRAY['[["1"],null]','[["2"],null]']
    AND array_agg(s.state ORDER BY w.group_sequence)=ARRAY['finished','started']
    AND array_agg(s.result_ref ORDER BY w.group_sequence)=ARRAY[pg_temp.id(22104),NULL]
    AND array_agg(s.payload_ref ORDER BY w.group_sequence)=ARRAY[pg_temp.id(22103),pg_temp.id(22104)]
  FROM agent_workflow_children w
  JOIN agent_steps s ON (s.organization,s.session_id,s.sequence)=(w.organization,w.parent_session,w.slot_sequence)
  JOIN agent_runs p ON (p.organization,p.id)=(w.organization,w.parent_id)
  JOIN agent_runs c ON (c.organization,c.id)=(w.organization,w.child_id)
  WHERE w.organization='red' AND w.parent_id=pg_temp.id(22000)),
  'new owner reads stage one and resumes stage two on the same tree with the committed input');
SELECT pg_temp.reject($q$SELECT agent_finish_step('red',pg_temp.id(22200),pg_temp.id(401),2,
  1,NULL,'{}','{}','{}','{}')$q$,'55000');
SELECT pg_temp.reject($q$SELECT agent_start_workflow_child('red',pg_temp.id(22000),pg_temp.id(403),3,
  pg_temp.id(22002),'[["2"]]','[["2"],null]',ROW(pg_temp.id(22300),pg_temp.id(22301),
  pg_temp.id(22302),pg_temp.id(73),'describe','describe-v1','shared',pg_temp.id(22104))::agent_helper_start)$q$,'23505');
SELECT FROM agent_finish_step('red',pg_temp.id(22200),pg_temp.id(403),3,1,NULL,'{}','{}','{}','{}');
SELECT pg_temp.verify(NOT EXISTS (SELECT FROM agent_runs WHERE id=pg_temp.id(22300)),
  'takeover cannot allocate a second child for stage two');
ROLLBACK;
\echo Verified sequential stage pins, shared tree, committed input and single admission after reconnect

GRANT SELECT,INSERT,UPDATE,DELETE,TRUNCATE ON agent_goals,agent_requirements,
  agent_goal_runs,agent_assessments,agent_assessment_runs,agent_requirement_results TO fixture_writer;
BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
INSERT INTO agent_content_bodies VALUES ('red',pg_temp.id(73000),'handle a refund'),
  ('red',pg_temp.id(73001),'refund'),('red',pg_temp.id(73002),'send confirmation'),
  ('red',pg_temp.id(73003),'observed refund'),('red',pg_temp.id(73004),'new terms');
INSERT INTO agent_goals(organization,goal_ref,version,owner_ref,evaluator_ref,definition_ref)
  VALUES ('red',pg_temp.id(73005),pg_temp.id(73006),pg_temp.id(73007),pg_temp.id(73008),pg_temp.id(73000)),
    ('red',pg_temp.id(73005),pg_temp.id(73009),pg_temp.id(73007),pg_temp.id(73010),pg_temp.id(73004));
INSERT INTO agent_requirements VALUES
  ('red',pg_temp.id(73005),pg_temp.id(73006),pg_temp.id(73011),pg_temp.id(73001)),
  ('red',pg_temp.id(73005),pg_temp.id(73006),pg_temp.id(73012),pg_temp.id(73002));
UPDATE agent_runs SET goal_ref=pg_temp.id(73005) WHERE id IN (pg_temp.id(69000),pg_temp.id(69010));
INSERT INTO agent_goal_runs SELECT 'red',pg_temp.id(73005),pg_temp.id(73006),pg_temp.id(n)
  FROM unnest(ARRAY[69000,69010]) n;
SELECT pg_temp.reject($q$INSERT INTO agent_goal_runs VALUES
  ('red',pg_temp.id(73005),pg_temp.id(73006),pg_temp.id(8100))$q$,'23503');
INSERT INTO agent_assessments(organization,id,goal_ref,version,evaluator_ref,assessed_at,overall,basis_ref,evidence_refs)
  VALUES ('red',pg_temp.id(73013),pg_temp.id(73005),pg_temp.id(73006),pg_temp.id(73008),
    now(),'unknown',pg_temp.id(73003),'{}');
INSERT INTO agent_assessment_runs VALUES ('red',pg_temp.id(73013),pg_temp.id(73005),pg_temp.id(73006),pg_temp.id(69000));
INSERT INTO agent_requirement_results VALUES
  ('red',pg_temp.id(73013),pg_temp.id(73005),pg_temp.id(73006),pg_temp.id(73012),'not_assessed','{}');
COMMIT;
BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
SELECT pg_temp.reject($q$INSERT INTO agent_assessment_runs VALUES
  ('red',pg_temp.id(73013),pg_temp.id(73005),pg_temp.id(73006),pg_temp.id(69010))$q$,'55000');
SELECT pg_temp.reject($q$INSERT INTO agent_requirements VALUES
  ('red',pg_temp.id(73005),pg_temp.id(73006),pg_temp.id(73014),pg_temp.id(73001))$q$,'55000');
SELECT pg_temp.reject($q$INSERT INTO agent_assessments VALUES
  ('red',pg_temp.id(73015),pg_temp.id(73005),pg_temp.id(73009),pg_temp.id(73008),
    now(),'achieved',pg_temp.id(73003),'{}')$q$,'23503');
INSERT INTO agent_assessments VALUES ('red',pg_temp.id(73015),pg_temp.id(73005),pg_temp.id(73006),pg_temp.id(73008),
  now(),'partially_achieved',pg_temp.id(73003),ARRAY[pg_temp.id(71012)]);
INSERT INTO agent_assessment_runs SELECT 'red',pg_temp.id(73015),goal_ref,version,run_id FROM agent_goal_runs;
INSERT INTO agent_requirement_results VALUES
  ('red',pg_temp.id(73015),pg_temp.id(73005),pg_temp.id(73006),pg_temp.id(73011),'achieved',ARRAY[pg_temp.id(71012)]),
  ('red',pg_temp.id(73015),pg_temp.id(73005),pg_temp.id(73006),pg_temp.id(73012),'unmet','{}');
SELECT pg_temp.reject($q$INSERT INTO agent_requirement_results VALUES
  ('red',pg_temp.id(73015),pg_temp.id(73005),pg_temp.id(73006),pg_temp.id(73014),'achieved','{}')$q$,'23503');
SELECT pg_temp.verify((SELECT count(DISTINCT s.session_id)=2 AND count(DISTINCT s.run_id)=2
  FROM agent_assessment_runs a JOIN agent_steps s USING(organization,run_id)
  WHERE a.assessment_id=pg_temp.id(73015)), 'one goal and two separate run histories');
SELECT pg_temp.verify((SELECT overall='unknown' AND result='not_assessed' FROM agent_assessments a
  JOIN agent_requirement_results r ON (a.organization,a.id)=(r.organization,r.assessment_id)
  WHERE a.id=pg_temp.id(73013)), 'checked overall and unchecked requirement stay distinct');
SELECT pg_temp.verify((SELECT a.overall='partially_achieved' AND r.result='achieved'
  AND r.evidence_refs=ARRAY[e.evidence_ref] AND e.attempt_id=pg_temp.id(69060)
  FROM agent_assessments a JOIN agent_requirement_results r ON (a.organization,a.id)=(r.organization,r.assessment_id)
  JOIN agent_action_evidence e ON e.organization=a.organization AND e.evidence_ref=ANY(a.evidence_refs)
  WHERE a.id=pg_temp.id(73015) AND r.requirement_ref=pg_temp.id(73011)), 'independent overall judgment and scoped evidence');
-- Reassign evaluation with a fresh immutable version. Reuse the exact owner,
-- definition, requirements, runs and receipt from the original version.
INSERT INTO agent_goals(organization,goal_ref,version,owner_ref,evaluator_ref,definition_ref)
 SELECT organization,goal_ref,pg_temp.id(73016),owner_ref,pg_temp.id(73010),definition_ref
 FROM agent_goals WHERE version=pg_temp.id(73006);
INSERT INTO agent_requirements
 SELECT organization,goal_ref,pg_temp.id(73016),requirement_ref,definition_ref
 FROM agent_requirements WHERE version=pg_temp.id(73006);
INSERT INTO agent_goal_runs
 SELECT organization,goal_ref,pg_temp.id(73016),run_id
 FROM agent_goal_runs WHERE version=pg_temp.id(73006);
INSERT INTO agent_assessments(organization,id,goal_ref,version,evaluator_ref,
 assessed_at,overall,basis_ref,evidence_refs)
 SELECT organization,pg_temp.id(73017),goal_ref,pg_temp.id(73016),pg_temp.id(73010),
 now(),'unknown',basis_ref,evidence_refs FROM agent_assessments WHERE id=pg_temp.id(73015);
INSERT INTO agent_assessment_runs SELECT organization,pg_temp.id(73017),goal_ref,version,run_id
 FROM agent_goal_runs WHERE version=pg_temp.id(73016);
SELECT pg_temp.verify((SELECT count(*)=2 AND count(DISTINCT owner_ref)=1
 AND count(DISTINCT definition_ref)=1 AND count(DISTINCT a.evaluator_ref)=2
 AND count(DISTINCT a.overall)=2 AND count(DISTINCT a.evidence_refs)=1
 AND bool_and(a.evidence_refs=ARRAY[pg_temp.id(71012)] AND e.attempt_id=pg_temp.id(69060))
 FROM agent_assessments a JOIN agent_goals g USING(organization,goal_ref,version)
 JOIN agent_action_evidence e ON e.organization=a.organization AND e.evidence_ref=ANY(a.evidence_refs)
 WHERE a.id IN (pg_temp.id(73015),pg_temp.id(73017))),
 'different evaluators retain distinct judgments on the identical receipt');
SELECT pg_temp.verify((SELECT count(*)=4 AND count(DISTINCT run_id)=2
 FROM agent_assessment_runs WHERE assessment_id IN (pg_temp.id(73015),pg_temp.id(73017))),
 'changing evaluators preserves the original two independent runs');
\echo Verified two evaluators with one owner, definition and receipt
SELECT pg_temp.reject($q$UPDATE agent_assessments SET overall='achieved'$q$,'23514');
SELECT pg_temp.reject($q$DELETE FROM agent_goal_runs$q$,'23514');
SELECT pg_temp.reject($q$TRUNCATE agent_requirement_results$q$,'23514');
ROLLBACK;
BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('blue');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_assessments) AND NOT EXISTS(SELECT FROM agent_goal_runs),
  'foreign judgments and run links invisible');
COMMIT;

-- This fixture's evaluator requires a provider receipt and a successful
-- confirmation. Do not infer either result from execution completion.
SELECT pg_temp.verify(EXISTS(SELECT FROM agent_action_evidence
 WHERE action_ref=pg_temp.id(99606) AND revision=pg_temp.id(99607)
 AND evidence_ref=pg_temp.id(99617) AND receipt_ref=pg_temp.id(99610))
 AND EXISTS(SELECT FROM agent_steps s JOIN agent_content_bodies b
 ON (s.organization,s.result_ref)=(b.organization,b.reference)
 WHERE s.run_id=pg_temp.id(99600) AND s.sequence=3 AND s.state='finished'
 AND convert_from(b.body,'UTF8')='email failed'), 'separate payment and email observations');
INSERT INTO agent_content_bodies VALUES ('red',pg_temp.id(99638),:'checked');
SELECT agent_start_step('red',pg_temp.id(99600),pg_temp.id(99609),2,'run_finished',NULL,NULL,NULL,'{}');
COMMIT;
BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
SELECT agent_complete_run(ROW('red',pg_temp.id(99600),pg_temp.id(99609),2,4,pg_temp.id(99638),
 '{}','{}',ARRAY[ROW(pg_temp.id(99630),pg_temp.id(99639),'checked','public',pg_temp.id(99638),
 pg_temp.id(99617))::agent_feed_fact],'{}')::agent_batch_finish,pg_temp.id(99602),pg_temp.id(99640));
INSERT INTO agent_assessments(organization,id,goal_ref,version,evaluator_ref,assessed_at,
 overall,basis_ref,evidence_refs)
 VALUES('red',pg_temp.id(99641),pg_temp.id(99623),pg_temp.id(99624),pg_temp.id(99626),
 now(),'partially_achieved',pg_temp.id(99638),ARRAY[pg_temp.id(99617)]);
INSERT INTO agent_assessment_runs VALUES
 ('red',pg_temp.id(99641),pg_temp.id(99623),pg_temp.id(99624),pg_temp.id(99600));
INSERT INTO agent_requirement_results VALUES
 ('red',pg_temp.id(99641),pg_temp.id(99623),pg_temp.id(99624),pg_temp.id(99627),'achieved',ARRAY[pg_temp.id(99617)]),
 ('red',pg_temp.id(99641),pg_temp.id(99623),pg_temp.id(99624),pg_temp.id(99628),'unmet','{}');

BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
SELECT pg_temp.verify((SELECT (fact).action='closed' AND (fact).requested_outcome='approved'
  AND (fact).review_evidence_ref=pg_temp.id(9314) AND (fact).reviewed_version=pg_temp.id(9306)
  AND requested_details=pg_temp.id(9310) AND effective_details=pg_temp.id(9310)
  FROM agent_load_approval_history('red',pg_temp.id(9305)) WHERE (fact).id=pg_temp.id(9325)),
  'retain the reviewed details and evidence of the committed approval');
SELECT pg_temp.verify(NOT EXISTS (SELECT FROM agent_load_approval_history('red',pg_temp.id(9205))),
  'a question is not an approval');
SELECT pg_temp.verify((SELECT count(*)=2 AND count(effective_details)=0
  FROM agent_load_approval_history('red',pg_temp.id(210))),'no inferred snapshot for pre-migration records');
INSERT INTO agent_content_bodies VALUES ('red',pg_temp.id(70030),'original'),
  ('red',pg_temp.id(70031),'replacement');
INSERT INTO agent_action_revisions VALUES ('red',pg_temp.id(72000),pg_temp.id(72001),pg_temp.id(70030)),
  ('red',pg_temp.id(72000),pg_temp.id(72002),pg_temp.id(70031));
INSERT INTO agent_decisions (organization,id,run_id,root_run_id,version,action_ref,revision,
  kind,asked_by,asked_by_refs,subject_ref,answered_by_role,timeline_ref,status)
  VALUES ('red',pg_temp.id(72003),pg_temp.id(69010),pg_temp.id(69010),pg_temp.id(72004),
    pg_temp.id(72000),pg_temp.id(72001),'approval','worker',ARRAY[pg_temp.id(69004)],
    pg_temp.id(72005),'reviewer',pg_temp.id(72006),'open');
INSERT INTO agent_decision_records(organization,id,decision_id,action,actor,effective_version,position)
  VALUES ('red',pg_temp.id(72007),pg_temp.id(72003),'opened','worker',pg_temp.id(72004),1);
UPDATE agent_decisions SET revision=pg_temp.id(72002),version=pg_temp.id(72008)
  WHERE id=pg_temp.id(72003);
INSERT INTO agent_decision_records(organization,id,decision_id,action,actor,effective_version,position,
  reviewed_version,requested_action_ref,requested_revision,requested_outcome,refusal)
  VALUES ('red',pg_temp.id(72009),pg_temp.id(72003),'refused','lee',pg_temp.id(72008),2,
    pg_temp.id(72004),pg_temp.id(72000),pg_temp.id(72001),'approved','changed'),
    ('red',pg_temp.id(72010),pg_temp.id(72003),'refused','lee',pg_temp.id(72008),3,
    pg_temp.id(72004),pg_temp.id(9308),pg_temp.id(9309),'approved','changed');
SELECT pg_temp.verify((SELECT original.body='original'::bytea AND replacement.body='replacement'::bytea
  AND (fact).action='refused' AND (fact).refusal='changed'
  FROM agent_load_approval_history('red',pg_temp.id(72003))
  JOIN agent_content_bodies original ON original.reference=requested_details
  JOIN agent_content_bodies replacement ON replacement.reference=effective_details
  WHERE (fact).position=2),'refused stale approval preserves both bindings');
SELECT pg_temp.verify((SELECT requested_details IS NULL AND effective_details=pg_temp.id(70031)
  FROM agent_load_approval_history('red',pg_temp.id(72003)) WHERE (fact).position=3),
  'forged request cannot resolve details of an unrelated approval');
SELECT pg_temp.reject($q$UPDATE agent_decision_records SET effective_revision=pg_temp.id(72002)
  WHERE id=pg_temp.id(72007)$q$,'23514');
SELECT pg_temp.reject($q$UPDATE agent_action_revisions SET details_ref=pg_temp.id(70031)
  WHERE revision=pg_temp.id(72001)$q$,'23514');
DELETE FROM agent_content_bodies WHERE reference=pg_temp.id(70030);
SELECT pg_temp.verify((SELECT effective_details=pg_temp.id(70030) AND (fact).effective_revision=pg_temp.id(72001)
  FROM agent_load_approval_history('red',pg_temp.id(72003)) WHERE (fact).position=1),
  'removal never rewrites the reviewed revision');
ROLLBACK;
BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('blue');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_load_approval_history('red',pg_temp.id(9305))),
  'foreign approval history is invisible');
COMMIT;

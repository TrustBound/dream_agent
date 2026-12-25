GRANT SELECT,INSERT,UPDATE,DELETE ON agent_dispatch_reviews TO fixture_writer;
BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
INSERT INTO agent_content_bodies VALUES('red',pg_temp.id(9310),'reviewed case');
DO $test$
DECLARE
  proposal agent_approved_dispatch := ROW('red',pg_temp.id(69010),pg_temp.id(69013),1,pg_temp.id(69012),
    pg_temp.id(9305),pg_temp.id(9325),ROW('red',pg_temp.id(9308),pg_temp.id(9309),pg_temp.id(9310))::agent_action_revisions,
    'resubmit',pg_temp.id(77000),'provider');
  proof agent_dispatch_authority := ROW(pg_current_xact_id(),proposal,pg_temp.id(77001),true);
  caller agent_respondent := ROW('red','lee',NULL,ARRAY[pg_temp.id(91)]);
  answer agent_reviewed_answer := ROW(pg_temp.id(9305),pg_temp.id(9306),pg_temp.id(9308),
    pg_temp.id(9309),'approved',NULL,NULL);
  review agent_answer_authority := ROW(pg_current_xact_id(),caller,ARRAY['reviewer'],pg_temp.id(77002),
    pg_temp.id(9306),answer,'case','v1',pg_temp.id(9314),'review_satisfied','allow');
  changed agent_answer_authority;
BEGIN
  BEGIN
    PERFORM agent_start_approved_attempt(proposal,proof);
    RAISE EXCEPTION 'A live tool grant alone cannot replace policy evidence';
  EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
  END;
  FOREACH changed IN ARRAY ARRAY[
    jsonb_populate_record(review,'{"policy_result":"review_denied"}'),
    jsonb_populate_record(review,'{"policy_result":"pending"}'),
    jsonb_populate_record(review,'{"review_policy_ref":"weaker"}'),
    jsonb_populate_record(review,'{"review_policy_version":"v2"}'),
    jsonb_populate_record(review,'{"checked_in":null}'),
    jsonb_populate_record(review,'{"review_evidence_ref":null}'),
    jsonb_populate_record(review,'{"effective_version":null}'),
    jsonb_populate_record(review,'{"respondent":{"submitter":"other"}}'),
    jsonb_populate_record(review,'{"respondent":{"agent_refs":[]}}'),
    jsonb_populate_record(review,'{"request":{"disposition":"denied"}}'),
    jsonb_populate_record(review,'{"request":{"revision":null}}')
  ] LOOP
    BEGIN
      PERFORM agent_start_policy_attempt(proposal,proof,changed);
      RAISE EXCEPTION 'A mismatched policy or reviewer must not dispatch';
    EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
    END;
  END LOOP;
  PERFORM pg_temp.verify(NOT EXISTS(SELECT FROM agent_action_attempts WHERE attempt_id=proposal.attempt),
    'no failed check starts a tool');
  PERFORM agent_start_policy_attempt(proposal,proof,review);
END
$test$;
SELECT pg_temp.verify((SELECT authority_ref=pg_temp.id(77002) AND review_evidence_ref=pg_temp.id(9314)
  FROM agent_dispatch_reviews WHERE attempt_id=pg_temp.id(77000))
  AND EXISTS(SELECT FROM agent_audit WHERE id=pg_temp.id(9325) AND event='decision.closed')
  AND EXISTS(SELECT FROM agent_audit WHERE id=pg_temp.id(9321) AND event='decision.refused'),
  'retain a fresh review proof and both accepted and refused submissions');
SELECT pg_temp.reject($q$DELETE FROM agent_dispatch_reviews$q$,'23514');
SET CONSTRAINTS ALL IMMEDIATE;
ROLLBACK;

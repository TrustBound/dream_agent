CREATE FUNCTION pg_temp.respond(event_offset integer, scenario text DEFAULT 'current') RETURNS text LANGUAGE plpgsql AS $$
DECLARE
  n integer := current_setting('fixture.run')::integer;
  by_case boolean := n IN (105000,107000);
  caller agent_respondent := ROW('red','lee',NULL,ARRAY[]::uuid[]);
  answer agent_reviewed_answer := ROW(pg_temp.id(n+5),pg_temp.id(n+6),pg_temp.id(104008),
    pg_temp.id(104009),'approved',NULL,NULL);
  proof agent_answer_authority := ROW(pg_current_xact_id(),caller,
    CASE WHEN by_case THEN ARRAY[]::text[] ELSE ARRAY['reviewer'] END,pg_temp.id(n+16),pg_temp.id(n+6),
    answer,CASE WHEN by_case THEN 'case' END,CASE WHEN by_case THEN 'v1' END,
    CASE WHEN by_case THEN pg_temp.id(n+14) END,CASE WHEN by_case THEN 'review_satisfied' END,'allow');
  saved agent_decision_records;
BEGIN
  CASE scenario
    WHEN 'wrong_evidence' THEN
      -- Both case records concern the same revision, but different decisions.
      proof.review_evidence_ref := pg_temp.id(CASE WHEN n=105000 THEN 107014 ELSE 105014 END);
    WHEN 'pending' THEN proof.policy_result := 'review_pending';
    WHEN 'revoked' THEN proof.verdict := 'revoked';
    WHEN 'changed' THEN
      answer.revision := pg_temp.id(n+50);
      proof.request := answer;
    WHEN 'current' THEN NULL;
  END CASE;
  saved := agent_save_answer(caller,answer,proof,pg_temp.id(n+event_offset),pg_temp.id(n+4));
  RETURN coalesce(saved.refusal,saved.requested_outcome);
END
$$;

CREATE FUNCTION pg_temp.check_pending() RETURNS void LANGUAGE plpgsql AS $$
DECLARE
  n integer := current_setting('fixture.run')::integer;
BEGIN
  IF n IN (105000,107000) THEN
    PERFORM pg_temp.verify(pg_temp.respond(40,'wrong_evidence')='evidence_mismatch',
      'a different review cannot lend its case evidence');
    PERFORM pg_temp.verify(pg_temp.respond(41,'pending')='review_unresolved',
      'pending review cannot approve');
  END IF;
  PERFORM pg_temp.verify(pg_temp.respond(42,'revoked')='authority_refused','lost authority');
  PERFORM pg_temp.verify(pg_temp.respond(43,'changed')='changed','changed action');
  PERFORM pg_temp.verify((SELECT (snapshot).status='waiting' AND cardinality(candidates)=0
    AND cardinality(decisions)=1 AND (decisions[1]).status='open'
    FROM agent_recovery_sources('red',pg_temp.id(n))),'reject invalid answers without resuming');
END
$$;

CREATE FUNCTION pg_temp.approve() RETURNS boolean LANGUAGE sql AS $$
  SELECT pg_temp.respond(30)='approved'
$$;

CREATE FUNCTION pg_temp.cancel() RETURNS boolean LANGUAGE plpgsql AS $$
DECLARE
  n integer := current_setting('fixture.run')::integer;
  caller agent_respondent := ROW('red','lee',NULL,ARRAY[]::uuid[]);
  request agent_control_request := ROW('red',pg_temp.id(n),pg_temp.id(n+3),'cancel',pg_temp.id(n+19));
  proof agent_control_authority := ROW(pg_current_xact_id(),caller,request,'allow',pg_temp.id(n+20));
BEGIN
  RETURN (agent_control_run(request,proof,pg_temp.id(401),2,pg_temp.id(n+21),pg_temp.id(n+30))).status='finished';
END
$$;

CREATE FUNCTION pg_temp.recover(winner text) RETURNS void LANGUAGE plpgsql AS $$
DECLARE
  n integer := current_setting('fixture.run')::integer;
  expected text := CASE WHEN winner='approve' THEN 'approved' ELSE 'cancelled' END;
  receipt uuid := CASE WHEN winner='approve' AND n=105000 THEN pg_temp.id(n+14) END;
BEGIN
  UPDATE agent_run_trees SET lease_until=clock_timestamp() WHERE root_run_id=pg_temp.id(n);
  PERFORM pg_temp.verify((agent_claim_tree('red',pg_temp.id(n),pg_temp.id(403),9007199254740993)).generation=3,
    'new owner acquired the tree');
  PERFORM pg_temp.verify((SELECT cardinality(decisions)=1 AND (decisions[1]).id=pg_temp.id(n+5)
    AND (decisions[1]).outcome=expected AND (decisions[1]).call_id='refund'
    AND (decisions[1]).action_ref=pg_temp.id(104008) AND (decisions[1]).revision=pg_temp.id(104009)
    AND cardinality(candidates)=CASE WHEN winner='approve' THEN 1 ELSE 0 END
    FROM agent_recovery_sources('red',pg_temp.id(n))),'recover exactly one reviewed action');
  PERFORM pg_temp.verify((SELECT count(*) FILTER(WHERE action='opened')=1
    AND count(*) FILTER(WHERE action='closed' AND requested_outcome=expected AND actor='lee'
      AND review_evidence_ref IS NOT DISTINCT FROM receipt)=1
    AND count(*) FILTER(WHERE action='refused' AND refusal='closed')=1
    FROM agent_decision_records WHERE decision_id=pg_temp.id(n+5)),
    'the winning review retained its evidence and the loser was refused');
END
$$;

SELECT FROM agent_open_decision('red',pg_temp.id(99600),pg_temp.id(99603),1,
 pg_temp.id(99642),pg_temp.id(99643),
 ROW(pg_temp.id(99631),pg_temp.id(99632),'approval',NULL,pg_temp.id(99604),
 pg_temp.id(99606),pg_temp.id(99607),pg_temp.id(99604),CASE WHEN NOT :policy THEN 'support_lead' END,
 CASE WHEN :policy THEN 'case' END,CASE WHEN :policy THEN 'v1' END,NULL,
 pg_temp.id(99633))::agent_decision_proposal,
 ARRAY[ROW(pg_temp.id(99650),'remind',NULL,now()+interval '30 minutes')::agent_decision_timer,
       ROW(pg_temp.id(99651),'escalate',pg_temp.id(99653),now()+interval '4 hours')::agent_decision_timer,
       ROW(pg_temp.id(99652),'deny',pg_temp.id(99654),now()+interval '24 hours')::agent_decision_timer],
 ROW(pg_temp.id(99644),pg_temp.id(99630),'support',NULL)::agent_opening_event);
COMMIT;
BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
SELECT pg_temp.verify((SELECT (snapshot).status='waiting' AND cardinality(pending_timers)=3
 AND cardinality(candidates)=0 FROM agent_recovery_sources('red',pg_temp.id(99600))),
 'approval must be parked with the example schedule before the first response');
CREATE FUNCTION pg_temp.decide(person text, roles text[], event_key integer, use_policy boolean)
 RETURNS agent_decision_records LANGUAGE plpgsql AS $body$
DECLARE
 caller agent_respondent := ROW('red',person,NULL,'{}');
 answer agent_reviewed_answer := ROW(pg_temp.id(99631),pg_temp.id(99632),pg_temp.id(99606),
   pg_temp.id(99607),'approved',NULL,NULL);
 basis agent_answer_authority := ROW(pg_current_xact_id(),caller,roles,pg_temp.id(99634),
   pg_temp.id(99632),answer,NULL,NULL,NULL,NULL,'allow');
BEGIN
 IF use_policy THEN
   basis.review_policy_ref := 'case';
   basis.review_policy_version := 'v1';
   basis.review_evidence_ref := CASE WHEN person='lee' THEN pg_temp.id(99645) END;
   basis.policy_result := CASE WHEN person='lee' THEN 'review_satisfied' ELSE 'review_pending' END;
 END IF;
 RETURN agent_save_answer(caller,answer,basis,pg_temp.id(event_key),pg_temp.id(99630));
END
$body$;
SELECT pg_temp.verify((pg_temp.decide('customer',ARRAY['customer'],99635,:policy)).refusal=
 CASE WHEN :policy THEN 'review_unresolved' ELSE 'role_missing' END,
 'receipt recipient cannot approve');
COMMIT;
BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
SELECT pg_temp.verify((SELECT status='open' FROM agent_decisions WHERE id=pg_temp.id(99631))
 AND NOT EXISTS(SELECT FROM agent_wakeups WHERE trigger_id=pg_temp.id(99635)),
 'unresolved review cannot close or wake the decision');
INSERT INTO agent_review_evidence(organization,id,decision_id,reviewed_version,
 review_policy_ref,review_policy_version,action_ref,revision)
 SELECT 'red',pg_temp.id(99645),pg_temp.id(99631),pg_temp.id(99632),'case','v1',
 pg_temp.id(99606),pg_temp.id(99607) WHERE :policy;
SELECT pg_temp.verify((pg_temp.decide('lee',ARRAY['support_lead'],99636,:policy)).action='closed',
 'qualified lead approves only the reviewed revision');

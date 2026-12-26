BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
SELECT pg_temp.verify((SELECT count(*) FILTER(WHERE action='opened')=1
    AND count(*) FILTER(WHERE action='closed' AND detail_ref=pg_temp.id(95211))=1
    AND count(*) FILTER(WHERE action='refused')=1
  FROM agent_decision_records WHERE decision_id=pg_temp.id(95205)),
  'one closure preserves the winning selection and the competing refusal');
SELECT pg_temp.verify((SELECT count(*)=1 FROM agent_wakeups WHERE target_id=pg_temp.id(95200)
  AND cause='decision.closed'),'one committed resolution produces one wake-up');
SELECT pg_temp.verify((agent_take_decision_answer('red',pg_temp.id(95200),pg_temp.id(403),3,
  pg_temp.id(95204),pg_temp.id(95216),pg_temp.id(95214),true)).answer_ref=pg_temp.id(95211),
  'consume the selected draft after a new connection');
SELECT agent_finish_step('red',pg_temp.id(95200),pg_temp.id(403),3,o.sequence,pg_temp.id(95211),'{}','{}','{}','{}')
  FROM agent_workflow_observations o WHERE o.decision_id=pg_temp.id(95205);
COMMIT;
BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
SELECT pg_temp.verify(agent_take_decision_answer('red',pg_temp.id(95200),pg_temp.id(403),3,
  pg_temp.id(95216),pg_temp.id(95217),pg_temp.id(95214),true) IS NULL,
  'a lost acknowledgement cannot authorize a second resolution');
SELECT pg_temp.verify((SELECT count(*)=1 AND bool_and(s.state='finished'
    AND convert_from(b.body,'UTF8')::jsonb='{"accept":1}'::jsonb)
  FROM agent_steps s JOIN agent_content_bodies b ON (b.organization,b.reference)=(s.organization,s.result_ref)
  WHERE s.run_id=pg_temp.id(95200) AND s.workflow_key='["review/round-2/decision"]'),
  'replay the committed answer for the named workflow step');
COMMIT;

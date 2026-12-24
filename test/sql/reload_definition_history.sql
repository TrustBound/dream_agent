BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('blue');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_definitions)
  AND NOT EXISTS(SELECT FROM agent_definition_pins) AND NOT EXISTS(SELECT FROM agent_definition_transitions)
  AND NOT EXISTS(SELECT FROM agent_definition_receipts) AND NOT EXISTS(SELECT FROM agent_definition_reviews),
  'foreign definition, transition, approvals and results are all hidden');
SELECT pg_temp.reject($q$INSERT INTO agent_definitions VALUES
  ('red',pg_temp.id(20003),'other',pg_temp.id(20026))$q$,'42501');
INSERT INTO agent_definitions VALUES('blue',pg_temp.id(20003),'original',pg_temp.id(20027));
SELECT agent_use_organization('red');
SELECT pg_temp.verify((SELECT previous.descriptor_ref=pg_temp.id(20005)
    AND next.descriptor_ref=pg_temp.id(20006) AND t.mapping_ref=pg_temp.id(20020)
    AND t.actor='sam' AND t.agent_refs=ARRAY[pg_temp.id(20018)] AND t.authority_ref=pg_temp.id(20019)
    AND t.valid AND t.validation_ref=pg_temp.id(20021) AND t.resulting_version=pg_temp.id(20024)
    AND r.target_key='["new",null]' AND s.workflow_key='["review",null]' AND s.result_ref=pg_temp.id(20008)
    AND d.effective_version=pg_temp.id(20011) AND a.disposition_ref=pg_temp.id(20025)
  FROM agent_definition_transitions t
  JOIN agent_definition_pins p ON (p.organization,p.run_id,p.run_version)=(t.organization,t.run_id,t.original_version)
  JOIN agent_definitions previous ON (previous.organization,previous.agent_ref,previous.definition_version)
    =(p.organization,p.agent_ref,p.definition_version)
  JOIN agent_definitions next ON (next.organization,next.agent_ref,next.definition_version)
    =(t.organization,t.target_agent_ref,t.target_definition_version)
  JOIN agent_definition_receipts r ON (r.organization,r.transition_id)=(t.organization,t.id)
  JOIN agent_steps s ON (s.organization,s.session_id,s.sequence)=(r.organization,r.session_id,r.sequence)
  JOIN agent_definition_reviews a ON (a.organization,a.transition_id)=(t.organization,t.id)
  JOIN agent_decision_records d ON (d.organization,d.decision_id,d.position)=(a.organization,a.decision_id,a.position)
  WHERE t.organization='red' AND t.id=pg_temp.id(20023)), 'exact historical transition recovered');
SELECT pg_temp.verify((SELECT NOT valid AND resulting_version IS NULL
  FROM agent_definition_transitions WHERE id=pg_temp.id(20022)),'failed validation remains distinct');
SELECT pg_temp.reject($q$INSERT INTO agent_definition_receipts VALUES
  ('red',pg_temp.id(20023),pg_temp.id(20000),pg_temp.id(20001),1,'["later",null]')$q$,'55000');
SELECT pg_temp.reject($q$INSERT INTO agent_definition_reviews VALUES
  ('red',pg_temp.id(20022),pg_temp.id(20000),pg_temp.id(20010),1,pg_temp.id(20025))$q$,'55000');
-- An existing, matching pin cannot become the target of a later change.
SELECT pg_temp.reject($q$INSERT INTO agent_definition_transitions
  (organization,id,run_id,original_version,target_agent_ref,target_definition_version,
    resulting_version,actor,agent_refs,authority_ref,mapping_ref,valid,validation_ref)
  SELECT organization,pg_temp.id(20029),run_id,resulting_version,target_agent_ref,'original',
    original_version,actor,agent_refs,authority_ref,mapping_ref,valid,validation_ref
    FROM agent_definition_transitions WHERE id=pg_temp.id(20023)$q$,'55000');
SELECT pg_temp.reject('UPDATE agent_definitions SET descriptor_ref=pg_temp.id(20026)','23514');
SELECT pg_temp.reject('DELETE FROM agent_definition_pins','23514');
SELECT pg_temp.reject('DELETE FROM agent_definition_transitions','23514');
SELECT pg_temp.reject('TRUNCATE agent_definition_reviews','23514');
SELECT pg_temp.reject('UPDATE agent_definition_receipts SET sequence=2','23514');
ROLLBACK;
\echo Verified immutable workflow versions, scoped transitions, decision dispositions and historical receipt links

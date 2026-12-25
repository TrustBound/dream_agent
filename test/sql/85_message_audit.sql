BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
INSERT INTO agent_sessions(organization,id,created_by) VALUES ('red',pg_temp.id(85000),'lee');
SELECT agent_publish_in_window('red','private channel','private key','fixed',3600000000000,
  pg_temp.id(85001),'v1',NULL,pg_temp.id(85002),pg_temp.id(85003),NULL,
  ARRAY[ROW(pg_temp.id(85004),pg_temp.id(85005),pg_temp.id(85000),pg_temp.id(85006))::agent_ordered_delivery]);
COMMIT;
BEGIN;
SET LOCAL ROLE agent_runtime;
SELECT agent_use_runtime_scope();
CREATE FUNCTION pg_temp.trace_delivery() RETURNS uuid LANGUAGE sql AS $$
  SELECT agent_start_delivery(ROW(pg_current_xact_id(),true,pg_temp.id(85007),'red',pg_temp.id(85001),
    pg_temp.id(85004),pg_temp.id(85005),pg_temp.id(85000),pg_temp.id(85008),pg_temp.id(85009),
    'v1','private name','lee',ARRAY['member'],'{}','explicit')::agent_delivery_start)
$$;
SELECT pg_temp.trace_delivery();
SELECT pg_temp.trace_delivery();
SELECT pg_temp.verify((SELECT count(*)=1 FROM agent_audit p
  JOIN agent_deliveries d ON d.organization=p.organization AND p.target=d.message_id::text
  JOIN agent_audit a ON a.organization=d.organization AND a.target=d.id::text AND a.run_id=d.run_id
  WHERE p.event='message.publication' AND p.outcome='accepted' AND p.actor=pg_temp.id(85003)::text
    AND d.id=pg_temp.id(85004) AND a.event='message.delivery' AND a.outcome='started'
    AND a.run_id=pg_temp.id(85008) AND a.agent_refs=ARRAY[pg_temp.id(85005)]
    AND a.actor=pg_temp.id(85005)::text AND a.detail_ref IS NULL AND p.detail_ref IS NULL
    AND row_to_json(p)::text NOT LIKE '%private%' AND row_to_json(a)::text NOT LIKE '%private%'),
    'one scoped publication and subscriber transition without routing labels or body');
ROLLBACK;
BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
SELECT pg_temp.verify((SELECT count(*)=1 AND bool_and(outcome='pending') FROM agent_audit
  WHERE event='message.delivery' AND target=pg_temp.id(85004)::text),'only pending survives rollback');
UPDATE agent_deliveries SET status='refused' WHERE id=pg_temp.id(85004);
SELECT pg_temp.verify(EXISTS(SELECT FROM agent_audit WHERE event='message.delivery'
  AND target=pg_temp.id(85004)::text AND outcome='refused'),'refusal event');
SET LOCAL dream_agent.organization='blue';
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_audit WHERE target IN
  (pg_temp.id(85001)::text,pg_temp.id(85004)::text)),'foreign events inaccessible');
ROLLBACK;

BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
CREATE TEMP TABLE prior_payment_state ON COMMIT DROP AS
 SELECT pg_temp.execution_state(pg_temp.id(30010)) AS snapshot;
SELECT pg_temp.reject($q$INSERT INTO agent_tool_evidence
 SELECT 'red',pg_temp.id(30010),pg_temp.id(30011),1,action_ref,revision,receipt_id,body_ref,pg_temp.id(30060)
 FROM fixture_payments$q$,'23505');
SELECT pg_temp.check_late(pg_temp.id(30010),snapshot,pg_temp.id(30065),pg_temp.id(30061))
 FROM prior_payment_state;
SELECT pg_temp.verify((SELECT status='finished' AND outcome->>'status'='cancelled'
 FROM agent_runs WHERE id=pg_temp.id(30010))
 AND NOT has_table_privilege(current_user,'fixture_payments','INSERT')
 AND (SELECT count(*)=1 FROM fixture_payments)
 AND (SELECT count(*)=1 FROM agent_tool_dispatches WHERE action_ref=pg_temp.id(30061))
 AND (SELECT count(*)=1 FROM agent_tool_evidence WHERE action_ref=pg_temp.id(30061))
 AND (SELECT count(*)=1 FROM agent_feed_entries WHERE provenance_ref=pg_temp.id(30061)),
 'one independent payment, one dispatch, one published observation and no restart');
COMMIT;
SET ROLE fixture_migrator;
DROP TABLE fixture_payments;
\echo Verified duplicate observation after payment, cancellation and reconnect

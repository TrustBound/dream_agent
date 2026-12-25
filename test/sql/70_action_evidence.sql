GRANT SELECT,INSERT,UPDATE,DELETE,TRUNCATE ON agent_action_evidence TO fixture_writer;
BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
INSERT INTO agent_content_bodies VALUES ('red',pg_temp.id(71001),'confirmed'),
  ('red',pg_temp.id(71002),'private receipt'),('red',pg_temp.id(71003),'another receipt');
CREATE FUNCTION pg_temp.observe(source integer,identity_key integer,candidate integer,attempt integer,receipt integer)
RETURNS agent_action_evidence LANGUAGE sql AS $$
  SELECT agent_save_action_evidence(ROW('red',pg_temp.id(source),pg_temp.id(identity_key),
    pg_temp.id(candidate),pg_temp.id(69040),pg_temp.id(69050),
    CASE WHEN attempt IS NOT NULL THEN pg_temp.id(attempt) END,'2026-01-01 07:00+00',pg_temp.id(71001),
    CASE WHEN receipt IS NOT NULL THEN pg_temp.id(receipt) END)::agent_action_evidence)
$$;
SELECT pg_temp.observe(71010,71011,71012,69060,71002);
SELECT pg_temp.verify((SELECT attempt_id=pg_temp.id(69060) AND evidence_ref=pg_temp.id(71012)
  FROM pg_temp.observe(71010,71011,71013,69061,71002)), 'different reporting run keeps first attribution');
SELECT pg_temp.reject($q$SELECT pg_temp.observe(71010,71011,71014,69062,71002)$q$,'55000');
SELECT pg_temp.reject($q$SELECT pg_temp.observe(71010,71011,71015,69060,71003)$q$,'55000');
SELECT pg_temp.verify((SELECT count(*)=1 FROM agent_action_evidence),'one source observation across attempts');
SELECT pg_temp.observe(71016,71011,71017,NULL,NULL);
SELECT pg_temp.observe(71010,71018,71019,69060,NULL);
SELECT pg_temp.verify((SELECT count(*)=3 AND count(attempt_id)=2 AND count(receipt_ref)=1
  FROM agent_action_evidence),'independent source, new observation and lookup without attempt');
DELETE FROM agent_content_bodies WHERE reference=pg_temp.id(71002);
SELECT pg_temp.verify((SELECT receipt_ref=pg_temp.id(71002) AND NOT agent_content_available(organization,receipt_ref)
  FROM pg_temp.observe(71010,71011,71020,NULL,71002)) AND
  (SELECT count(*)=2 FROM agent_action_attempts WHERE action_ref=pg_temp.id(69040)),
  'replay never restores receipt bytes or dispatches another write');
SELECT pg_temp.reject($q$UPDATE agent_action_evidence SET receipt_ref=NULL$q$,'23514');
SELECT pg_temp.reject($q$DELETE FROM agent_action_evidence$q$,'23514');
SELECT pg_temp.reject($q$TRUNCATE agent_action_evidence$q$,'23514');
COMMIT;
BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('blue');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_action_evidence),'foreign evidence invisible');
COMMIT;

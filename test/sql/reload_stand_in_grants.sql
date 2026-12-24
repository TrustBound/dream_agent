BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
SELECT pg_temp.verify((SELECT issued.event='stand_in.grant' AND revoked.event='stand_in.withdraw'
    AND issued.actor='dana' AND revoked.actor=issued.actor AND issued.target=g.grant_id
    AND revoked.target=issued.target AND issued.detail_ref=pg_temp.id(29001)
    AND g.issued_at=issued.at AND g.withdrawn_at=revoked.at
    AND g.agent_ref=pg_temp.id(29000)
  FROM agent_stand_in_grants g
  JOIN agent_audit issued ON g.issued_event=issued.id
  JOIN agent_audit revoked ON g.withdrawn_event=revoked.id
  WHERE g.grant_id='calendar'), 'issuer, agent and withdrawal reconstruct after reconnect');
SELECT pg_temp.reject($q$SELECT agent_require_stand_in(ROW('red','calendar','dana',pg_temp.id(29000)))$q$,'42501');
SELECT pg_temp.reject($q$SELECT agent_require_stand_in(ROW('red','expired','dana',pg_temp.id(29000)))$q$,'42501');
SELECT pg_temp.verify((agent_require_stand_in(
  ROW('red','use-first','dana',pg_temp.id(29000)))).issued_event=pg_temp.id(29005),
  'a distinct live grant for the same person and agent has its own identity');
SELECT agent_use_organization('blue');
SELECT pg_temp.verify((agent_require_stand_in(
  ROW('blue','calendar','dana',pg_temp.id(29000)))).issued_event=pg_temp.id(29007),
  'equal identifiers in a different organization do not share a withdrawal');
COMMIT;

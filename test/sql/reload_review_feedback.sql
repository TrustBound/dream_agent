BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
UPDATE agent_run_trees SET generation=generation+1,owner=pg_temp.id(403)
  WHERE organization='red' AND root_run_id=pg_temp.id(44000);
COMMIT;

BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('blue');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_review_feedback),'isolate the original writer');
COMMIT;

BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
WITH round AS (SELECT ROW('red',pg_temp.id(44000),pg_temp.id(44100),pg_temp.id(44101),
    pg_temp.id(72),'measure-v1',pg_temp.id(44104),pg_temp.id(44200),
    '["review/round-1"]',pg_temp.id(44204),pg_temp.id(44301))::agent_review_target AS target)
SELECT pg_temp.verify((agent_accept_review_feedback(target,pg_temp.id(403),3,pg_temp.id(44002),
    ROW(pg_current_xact_id(),true,pg_temp.id(44306),target)::agent_review_grant)).authority_ref=pg_temp.id(44300),
    'a new authorized owner recovers the original receipt') FROM round;
SELECT pg_temp.verify((SELECT count(*)=2 FROM agent_session_inputs WHERE session_id=pg_temp.id(44101))
  AND (SELECT count(*)=1 FROM agent_review_feedback f JOIN agent_session_inputs i
    ON (i.organization,i.session_id,i.accepted_position)=(f.organization,f.writer_session,f.accepted_position)
    WHERE i.source_ref=pg_temp.id(44301) AND i.source_item=pg_temp.id(44200)
      AND f.writer_id=pg_temp.id(44100) AND i.accepted_position=2),
  'one rejected review reaches the original session once after reconnect');
COMMIT;
\echo Verified review delivery, order, rollback, current authority and replay after takeover

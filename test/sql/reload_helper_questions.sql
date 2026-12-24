-- A separate connection has neither a subscription nor the call stack.
BEGIN;
SET LOCAL ROLE fixture_writer;
SET LOCAL dream_agent.organization='red';
SELECT pg_temp.verify((SELECT d.run_id=pg_temp.id(13200) AND d.root_run_id=pg_temp.id(13000)
    AND d.asked_by='lead/researcher-2' AND d.asked_by_refs=ARRAY[pg_temp.id(70),pg_temp.id(72)]
    AND r.started_by='lee' AND r.started_by_roles=ARRAY['member'] AND h.actor='lee'
    AND h.opened_session_id=pg_temp.id(13201) AND h.opened_step=2
    FROM agent_decisions d JOIN agent_runs r ON (r.organization,r.id)=(d.organization,d.run_id)
    JOIN agent_decision_records h ON (h.organization,h.decision_id)=(d.organization,d.id)
    WHERE d.id=pg_temp.id(13206) AND h.action='opened')
    AND (SELECT actor='pat' FROM agent_audit WHERE id=pg_temp.id(13213)),
  'the original caller and helper path remain distinct from the respondent');
SELECT pg_temp.verify((SELECT array_agg(event_id ORDER BY position)=
      ARRAY[pg_temp.id(13110),pg_temp.id(13210),pg_temp.id(13213)]
    AND array_agg(position ORDER BY position)=ARRAY[1,2,3]::bigint[]
    AND array_agg(provenance_ref ORDER BY position)=
      ARRAY[pg_temp.id(13106),pg_temp.id(13206),pg_temp.id(13206)]
    AND array_agg(run_id ORDER BY position)=
      ARRAY[pg_temp.id(13100),pg_temp.id(13200),pg_temp.id(13200)]
    AND bool_and(visibility='public' AND payload_ref IS NULL)
    FROM agent_feed_entries WHERE feed_id=pg_temp.id(13004)),
  'one combined feed preserves both openings and the closure without the private answer');
SELECT pg_temp.verify((SELECT cardinality(candidates)=1 AND (candidates[1]).trigger_id=pg_temp.id(13213)
    FROM agent_recovery_sources('red',pg_temp.id(13200))),
  'recovery finds the committed answer for the second child');
CREATE FUNCTION pg_temp.take_question(member integer,expected integer)
RETURNS agent_decisions LANGUAGE sql AS $$
  SELECT agent_take_decision_answer('red',pg_temp.id(member),pg_temp.id(401),2,
    pg_temp.id(expected),pg_temp.id(13214),pg_temp.id(13213),true)
$$;
SELECT pg_temp.verify(pg_temp.take_question(13000,13003) IS NULL,'the parent cannot take a child answer');
SELECT pg_temp.verify(pg_temp.take_question(13100,13105) IS NULL,
  'the sibling with the same provider call ID cannot take this answer');
SELECT pg_temp.verify((pg_temp.take_question(13200,13205)).answer_ref=pg_temp.id(13211),
  'only the intended child gets the authorized answer');
COMMIT;

BEGIN;
SET LOCAL ROLE fixture_writer;
SET LOCAL dream_agent.organization='red';
SELECT pg_temp.verify(pg_temp.take_question(13200,13205) IS NULL,
  'redelivery cannot repeat the transition');
SELECT pg_temp.verify((SELECT status='running' AND run_version=pg_temp.id(13214)
    FROM agent_runs WHERE id=pg_temp.id(13200))
    AND (SELECT state='finished' AND result_ref=pg_temp.id(13211)
      FROM agent_steps WHERE run_id=pg_temp.id(13200) AND sequence=2)
    AND (SELECT state='started' AND result_ref IS NULL
      FROM agent_steps WHERE run_id=pg_temp.id(13100) AND sequence=2)
    AND (SELECT status='open' FROM agent_decisions WHERE id=pg_temp.id(13106))
    AND (SELECT count(*)=2 FROM agent_runs WHERE id IN (pg_temp.id(13000),pg_temp.id(13100)) AND status='waiting')
    AND (SELECT disposition='consumed' AND target_id=pg_temp.id(13200)
      FROM agent_wakeups WHERE trigger_id=pg_temp.id(13213)),
  'answer consumption advances exactly one private child journal and leaves the other waits alone');
COMMIT;
\echo Verified helper question attribution, shared feed and exclusive child recovery after reconnect

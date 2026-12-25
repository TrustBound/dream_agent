BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
SELECT pg_temp.verify(agent_observe_run('red',pg_temp.id(89400),pg_temp.id(89402),'on_pause_or_finish')
    =pg_temp.id(89405) AND agent_observe_run('red',pg_temp.id(89400),pg_temp.id(89402),'on_finish')
    =pg_temp.id(89408) AND EXISTS(SELECT FROM agent_runs WHERE id=pg_temp.id(89400)
      AND status='finished' AND outcome->>'status'='completed' AND run_version=pg_temp.id(89408)),
  'return each selected committed transition even after another owner completed');
COMMIT;
\echo Verified distinct pause and completion observations across takeover

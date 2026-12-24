BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
SELECT pg_temp.verify((SELECT array_agg(input_order ORDER BY id)=ARRAY['shared','per_source']
  FROM agent_sessions WHERE id IN (pg_temp.id(31001),pg_temp.id(31002)) AND active_agent=pg_temp.id(31004)),
  'handoff preserves both orders after reconnect');
SELECT pg_temp.reject($q$UPDATE agent_sessions SET input_order='per_source' WHERE id=pg_temp.id(31000)$q$,'23514');
UPDATE agent_sessions SET input_order='per_source' WHERE id=pg_temp.id(31002);
SELECT agent_use_organization('blue');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_sessions WHERE id=pg_temp.id(31002)),
  'foreign session ordering is private');
COMMIT;
\echo Verified omitted session ordering and immutable choices through handoff and reconnect

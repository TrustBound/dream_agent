BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
CREATE FUNCTION pg_temp.observe(member integer, accepted integer, choice agent_return_when)
RETURNS uuid LANGUAGE sql AS $$
  SELECT agent_observe_run('red',pg_temp.id(member),pg_temp.id(accepted),choice)
$$;
SELECT pg_temp.verify(pg_temp.observe(8910,8912,'on_pause_or_finish')=pg_temp.id(8913)
  AND pg_temp.observe(8910,8912,'on_finish')=pg_temp.id(8913)
  AND EXISTS(SELECT FROM agent_runs WHERE id=pg_temp.id(8910) AND outcome->>'status'='failed'),
  'reconnected observers see the committed failure after takeover');
SELECT pg_temp.verify(pg_temp.observe(42000,42002,'on_pause_or_finish')=pg_temp.id(42007)
  AND pg_temp.observe(42000,42002,'on_finish')=pg_temp.id(42009)
  AND pg_temp.observe(42000,42010,'on_finish') IS NULL,
  'a later explicit resume cannot replace the pause or cancellation');
SELECT pg_temp.verify(pg_temp.observe(89400,89402,'on_pause_or_finish')=pg_temp.id(89405)
  AND pg_temp.observe(89400,89402,'on_finish')=pg_temp.id(89408),
  'a missed pause remains observable after successful completion');
SELECT pg_temp.verify((SELECT count(*)=2 FROM (
  SELECT session_id FROM agent_session_inputs i LEFT JOIN agent_input_processing p
    USING(organization,session_id,accepted_position)
  WHERE i.organization='red' AND session_id IN (pg_temp.id(8911),pg_temp.id(42001))
  GROUP BY session_id HAVING array_agg(source_ref ORDER BY accepted_position)
      =ARRAY[pg_temp.id(89701),pg_temp.id(89702),pg_temp.id(89701)]
    AND array_agg(source_item ORDER BY accepted_position)
      =ARRAY[pg_temp.id(89711),pg_temp.id(89711),pg_temp.id(89712)]
    AND count(processing_position)=0) pending), 'waiting callers never consume queued requests');
SELECT pg_temp.verify(agent_process_ordered_input('red',pg_temp.id(42001),pg_temp.id(89702),
    pg_temp.id(89711),'started') IS NULL,'shared order still holds across sources');
ROLLBACK;
\echo Verified reconnected pause, completion, failure and cancellation observers with interleaved sources

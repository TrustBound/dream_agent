GRANT SELECT, INSERT, UPDATE, DELETE, TRUNCATE ON agent_usage, agent_audit,
  agent_budgets, agent_exposure, agent_billable_attempts, agent_feeds,
  agent_feed_entries TO fixture_writer;

SET ROLE fixture_migrator;
SELECT pg_temp.verify((SELECT array_agg(version) FROM agent_schema_version) = ARRAY[3],
                      'ledger schema version');
SET ROLE fixture_writer;
BEGIN;
SET LOCAL dream_agent.organization = 'red';
INSERT INTO agent_billable_attempts
  (organization, attempt_id, run_id, session_id, sequence, provider, model, started_at)
VALUES
  ('red', pg_temp.id(300), pg_temp.id(10), pg_temp.id(1), 1, 'example', 'small', now()),
  ('red', pg_temp.id(301), pg_temp.id(10), pg_temp.id(1), 1, 'example', 'small', now());
-- Test values from the design's example. No migration creates a budget.
INSERT INTO agent_budgets (organization, id, scope, amount, unit, spend_mode) VALUES
  ('red', pg_temp.id(310), 'organization', 5000000, 'microdollars', 'reservation'),
  ('red', pg_temp.id(311), 'organization', 500, 'credits', 'reported_spend');
INSERT INTO agent_exposure
  (organization, budget_id, attempt_id, bound_amount, outstanding_amount, price_version,
   conversion_version)
VALUES
  ('red', pg_temp.id(310), pg_temp.id(300), 1250, 1250, 'catalog', NULL),
  ('red', pg_temp.id(311), pg_temp.id(301), NULL, NULL, 'catalog', 'credits-v1');
COMMIT;

BEGIN;
SET LOCAL dream_agent.organization = 'red';
INSERT INTO agent_usage (organization, id, run_id, root_run_id, session_id, sequence,
  provider, model, attempt_id, provider_message_id, input_tokens, output_tokens,
  cache_write_tokens, cache_read_tokens, requests, tool_uses, cost_microdollars,
  price_version, converted_amount, conversion_unit, conversion_version)
VALUES ('red', pg_temp.id(320), pg_temp.id(10), pg_temp.id(10), pg_temp.id(1), 1,
  'example', 'small', pg_temp.id(300), 'message', 10, 2, 0, 0, 1, 0, 1250,
  'catalog', 2, 'credits', 'credits-v1');
UPDATE agent_exposure SET settled_at = now(), outstanding_amount = 0
  WHERE organization = 'red' AND attempt_id = pg_temp.id(300) AND budget_id = pg_temp.id(310);
INSERT INTO agent_audit (organization, id, run_id, actor, authority_agent_ref, agent_refs,
                         event, target, outcome, detail_ref)
  VALUES ('red', pg_temp.id(330), pg_temp.id(11), 'Helper', pg_temp.id(71), ARRAY[pg_temp.id(70)],
          'tool.allowed', 'lookup', 'allowed', pg_temp.id(331));
INSERT INTO agent_feeds (organization, id, root_run_id)
  VALUES ('red', pg_temp.id(340), pg_temp.id(10));
INSERT INTO agent_feed_entries (organization, feed_id, position, event_id, root_run_id,
  run_id, session_id, step_sequence, event, visibility, payload_ref, provenance_ref, at)
VALUES
  ('red', pg_temp.id(340), 1, pg_temp.id(341), pg_temp.id(10), pg_temp.id(10),
   pg_temp.id(1), 1, 'draft_delta', 'diagnostic', pg_temp.id(342), pg_temp.id(343), now()),
  ('red', pg_temp.id(340), 2, pg_temp.id(344), pg_temp.id(10), pg_temp.id(11),
   pg_temp.id(1), 2, 'step_finished', 'public', NULL, pg_temp.id(345), now());
COMMIT;

BEGIN;
SET LOCAL dream_agent.organization = 'red';
DO $test$
BEGIN
  PERFORM pg_temp.verify((SELECT u.input_tokens = 10 AND u.output_tokens = 2
    AND u.cost_microdollars = 1250 AND u.converted_amount = 2 AND u.price_version = e.price_version
    AND u.conversion_version = 'credits-v1' AND e.settled_at IS NOT NULL AND e.outstanding_amount = 0
    AND b.spend_mode = 'reservation' AND b.unit = 'microdollars'
    FROM agent_usage u JOIN agent_exposure e USING (organization, attempt_id)
      JOIN agent_budgets b ON (b.organization,b.id) = (e.organization,e.budget_id)
    WHERE u.organization = 'red' AND u.attempt_id = pg_temp.id(300)), 'usage tied to settled attempt');
  PERFORM pg_temp.verify((SELECT u.id IS NULL AND e.outstanding_amount IS NULL
    AND e.settled_at IS NULL AND e.conversion_version = 'credits-v1'
    FROM agent_exposure e LEFT JOIN agent_usage u USING (organization,attempt_id)
    WHERE e.organization = 'red' AND e.attempt_id = pg_temp.id(301)), 'unpriced outstanding attempt');
  PERFORM pg_temp.verify((SELECT authority_agent_ref = pg_temp.id(71)
    AND agent_refs = ARRAY[pg_temp.id(70)] AND detail_ref = pg_temp.id(331)
    FROM agent_audit WHERE organization = 'red' AND id = pg_temp.id(330)), 'audit identities and detail link');
  PERFORM pg_temp.verify((SELECT array_agg(run_id ORDER BY position)
    FROM agent_feed_entries WHERE organization = 'red' AND feed_id = pg_temp.id(340))
    = ARRAY[pg_temp.id(10),pg_temp.id(11)], 'feed order across lead and child');
  PERFORM pg_temp.verify((SELECT event_id = pg_temp.id(344) AND visibility = 'public'
    AND provenance_ref = pg_temp.id(345) AND payload_ref IS NULL AND step_sequence = 2
    FROM agent_feed_entries WHERE organization = 'red' AND feed_id = pg_temp.id(340)
      AND position > 1), 'resume with provenance after a missing payload');
  PERFORM pg_temp.reject($q$INSERT INTO agent_budgets (organization,id,scope,amount,unit)
    VALUES ('red',pg_temp.id(312),'organization',500,'credits')$q$, '23502');
  PERFORM pg_temp.reject($q$UPDATE agent_budgets SET spend_mode = 'automatic'
    WHERE organization = 'red' AND id = pg_temp.id(311)$q$, '23514');
  PERFORM pg_temp.reject($q$UPDATE agent_usage SET model = 'other' WHERE id = pg_temp.id(320)$q$, '23503');
  PERFORM pg_temp.reject($q$UPDATE agent_usage SET sequence = 2 WHERE id = pg_temp.id(320)$q$, '23503');
  PERFORM pg_temp.reject($q$INSERT INTO agent_usage
    (organization,id,run_id,root_run_id,session_id,sequence,provider,model,attempt_id,
     provider_message_id,input_tokens,output_tokens,cache_write_tokens,cache_read_tokens,requests,tool_uses)
    VALUES ('red',pg_temp.id(321),pg_temp.id(10),pg_temp.id(10),pg_temp.id(1),1,'example',
            'small',pg_temp.id(301),'message',10,2,0,0,1,0)$q$, '23505');
  PERFORM pg_temp.reject('UPDATE agent_audit SET detail_ref = NULL', '23514');
  PERFORM pg_temp.reject('DELETE FROM agent_audit', '23514');
  PERFORM pg_temp.reject('TRUNCATE agent_audit', '23514');
  PERFORM pg_temp.reject('DELETE FROM agent_feed_entries', '23514');
  PERFORM pg_temp.reject($q$UPDATE agent_feed_entries SET visibility = 'public'$q$, '23514');
  PERFORM pg_temp.reject('TRUNCATE agent_feed_entries', '23514');
  PERFORM pg_temp.reject($q$INSERT INTO agent_feed_entries
    (organization,feed_id,position,event_id,root_run_id,run_id,session_id,step_sequence,event,visibility,at)
    VALUES ('red',pg_temp.id(340),3,pg_temp.id(346),pg_temp.id(10),pg_temp.id(11),pg_temp.id(1),
            1,'step_finished','public',now())$q$, '23503');
  PERFORM pg_temp.reject($q$INSERT INTO agent_feed_entries
    (organization,feed_id,position,event_id,root_run_id,run_id,session_id,event,visibility,at)
    VALUES ('red',pg_temp.id(340),3,pg_temp.id(346),pg_temp.id(12),pg_temp.id(12),pg_temp.id(2),
            'run_waiting','public',now())$q$, '23503');
  PERFORM pg_temp.reject($q$INSERT INTO agent_feed_entries
    (organization,feed_id,position,event_id,root_run_id,run_id,session_id,event,visibility,at)
    VALUES ('red',pg_temp.id(340),2,pg_temp.id(346),pg_temp.id(10),pg_temp.id(11),pg_temp.id(1),
            'run_waiting','public',now())$q$, '23505');
  PERFORM pg_temp.reject($q$INSERT INTO agent_feed_entries
    (organization,feed_id,position,event_id,root_run_id,run_id,session_id,event,visibility,at)
    VALUES ('red',pg_temp.id(340),3,pg_temp.id(344),pg_temp.id(10),pg_temp.id(11),pg_temp.id(1),
            'run_waiting','public',now())$q$, '23505');
END
$test$;
COMMIT;
BEGIN;
SET LOCAL dream_agent.organization = 'blue';
DO $test$
BEGIN
  PERFORM pg_temp.verify(NOT EXISTS (SELECT FROM agent_feed_entries), 'foreign events');
  PERFORM pg_temp.verify(NOT EXISTS (SELECT FROM agent_feeds), 'foreign feeds');
  PERFORM pg_temp.verify(NOT EXISTS (SELECT FROM agent_audit), 'foreign audit');
  PERFORM pg_temp.verify(NOT EXISTS (SELECT FROM agent_usage), 'foreign usage');
  PERFORM pg_temp.verify(NOT EXISTS (SELECT FROM agent_budgets), 'foreign budget');
  PERFORM pg_temp.verify(NOT EXISTS (SELECT FROM agent_exposure), 'foreign exposure');
  PERFORM pg_temp.verify(NOT EXISTS (SELECT FROM agent_billable_attempts), 'foreign attempt');
  PERFORM pg_temp.reject($q$INSERT INTO agent_audit
    (organization,id,run_id,actor,agent_refs,event,target,outcome)
    VALUES ('blue',pg_temp.id(350),pg_temp.id(10),'lee','{}','run.cancelled','helper','ok')$q$, '23503');
  INSERT INTO agent_budgets (organization,id,scope,amount,unit,spend_mode)
    VALUES ('blue',pg_temp.id(310),'organization',500,'credits','reported_spend');
  PERFORM pg_temp.reject($q$INSERT INTO agent_exposure (organization,budget_id,attempt_id)
    VALUES ('blue',pg_temp.id(310),pg_temp.id(300))$q$, '23503');
END
$test$;
COMMIT;
RESET ROLE;
\echo 'Verified scoped attempts, usage, unresolved exposure, audit history and feed positions'

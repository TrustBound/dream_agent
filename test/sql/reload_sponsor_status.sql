SET ROLE fixture_writer;
BEGIN;
SELECT agent_use_organization('red');
SELECT pg_temp.verify(agent_lock_sponsor_status('red',pg_temp.id(93001))='suspended','a new process sees suspension');
WITH submission AS (SELECT ROW('red',pg_temp.id(93001),'v2','lee','restore')::agent_sponsor_change AS change)
SELECT pg_temp.verify(agent_save_sponsor_change(change,
  ROW(pg_current_xact_id(),'lee',change,'deny',pg_temp.id(93006)),pg_temp.id(93007))='suspended',
  'an unrelated actor cannot lift the suspension under a new definition') FROM submission;
SELECT pg_temp.verify((SELECT changed_by_event=pg_temp.id(93005) FROM agent_sponsor_status
  WHERE agent_ref=pg_temp.id(93001)),'the denied request leaves the original change attached');
COMMIT;

BEGIN;
SELECT agent_use_organization('red');
WITH submission AS (SELECT ROW('red',pg_temp.id(93001),'v2','mira','restore')::agent_sponsor_change AS change)
SELECT pg_temp.verify(agent_save_sponsor_change(change,
  ROW(pg_current_xact_id(),'mira',change,'allow',pg_temp.id(93008)),pg_temp.id(93009))='enabled',
  'another current sponsor can restore the agent') FROM submission;
COMMIT;
BEGIN;
SELECT agent_use_organization('red');
SELECT pg_temp.verify((SELECT status='enabled' AND changed_by_event=pg_temp.id(93009)
  FROM agent_sponsor_status WHERE agent_ref=pg_temp.id(93001)) AND
  (SELECT array_agg(actor ORDER BY id)=ARRAY['alex','lee','mira'] AND
    array_agg(outcome ORDER BY id)=ARRAY['applied','denied','applied'] AND
    array_agg(event ORDER BY id)=ARRAY['sponsor.suspend','sponsor.restore','sponsor.restore']
    FROM agent_audit WHERE target=pg_temp.id(93001)::text),
  'both changes and the refusal keep their actual actors and target');
SELECT agent_use_organization('blue');
SELECT pg_temp.verify(agent_lock_sponsor_status('blue',pg_temp.id(93001))='suspended',
  'restoration never changes a different organization');
COMMIT;

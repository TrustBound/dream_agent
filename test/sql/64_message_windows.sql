BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
SELECT pg_temp.verify(NOT agent_window_open('fixed',3600000000000,now(),now()+interval '50 minutes',now()+interval '1 hour')
  AND agent_window_open('sliding',3600000000000,now(),now()+interval '50 minutes',now()+interval '1 hour')
  AND NOT agent_window_open('sliding',3600000000000,now(),now()+interval '50 minutes',now()+interval '110 minutes'),
  'a duplicate extends only the sliding window and the exact deadline is outside');
SELECT pg_temp.verify(agent_window_open('fixed',1001,now(),NULL,now()+interval '1 microsecond')
  AND NOT agent_window_open('fixed',1000,now(),NULL,now()+interval '1 microsecond'),
  'compare the supplied duration without rounding it to the clock resolution');
CREATE FUNCTION pg_temp.window_event(k text, policy agent_window_mode, duration_ns numeric, n integer)
RETURNS uuid LANGUAGE sql AS $$
  SELECT agent_publish_in_window('red','orders',k,policy,duration_ns,pg_temp.id(n),'v1',NULL,
    pg_temp.id(33003),pg_temp.id(33004),NULL,
    ARRAY[ROW(pg_temp.id(n+1),pg_temp.id(33007),NULL,pg_temp.id(n+2))::agent_ordered_delivery])
$$;
SELECT pg_temp.reject($q$SELECT pg_temp.window_event('invalid',NULL,1,64000)$q$,'22023');
SELECT pg_temp.reject($q$SELECT pg_temp.window_event('invalid','fixed',NULL,64000)$q$,'22023');
SELECT pg_temp.reject($q$SELECT pg_temp.window_event('invalid','fixed',0,64000)$q$,'22023');
SELECT pg_temp.reject($q$SELECT pg_temp.window_event('invalid','sliding',-1,64000)$q$,'22023');
SELECT pg_temp.verify(pg_temp.window_event('one','fixed',3600000000000,64000)=pg_temp.id(33021),
  'the first call after upgrade observes an existing accepted publication');
SELECT pg_temp.verify(pg_temp.window_event('fixed-window','fixed',3600000000000,64010)=pg_temp.id(64010),'new fixed event');
SELECT pg_temp.verify(pg_temp.window_event('fixed-window','fixed',3600000000000,64020)=pg_temp.id(64010),'fixed replay');
SELECT pg_temp.verify((SELECT latest_duplicate IS NULL FROM agent_publication_locks WHERE message_key='fixed-window'),
  'fixed duplicate keeps its original anchor');
SELECT pg_temp.verify(pg_temp.window_event('sliding-window','sliding',3600000000000,64030)=pg_temp.id(64030),
  'a new intentional key with the same payload starts its own window');
SAVEPOINT before_duplicate;
SELECT pg_temp.verify(pg_temp.window_event('sliding-window','sliding',3600000000000,64040)=pg_temp.id(64030),'sliding replay');
SELECT pg_temp.verify((SELECT latest_duplicate IS NOT NULL FROM agent_publication_locks WHERE message_key='sliding-window')
  AND (SELECT count(*)=1 FROM agent_deliveries WHERE message_id=pg_temp.id(64030)),
  'a sliding duplicate moves only its own anchor and creates no extra delivery');
ROLLBACK TO before_duplicate;
SELECT pg_temp.verify((SELECT latest_duplicate IS NULL FROM agent_publication_locks WHERE message_key='sliding-window'),
  'rollback restores the previous anchor');
ROLLBACK;
\echo Verified fixed and sliding publication windows and exact expiry

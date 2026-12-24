SET ROLE fixture_writer;
BEGIN;
SELECT agent_use_organization('red');
SELECT pg_temp.verify((SELECT count(*)=3 FROM agent_helper_messages),
   'all accepted messages survive reconnect exactly once');
SELECT pg_temp.verify((SELECT count(*)=2 FROM agent_runs WHERE session_id=pg_temp.id(21011)),
   'no duplicate continuation');
SELECT pg_temp.verify((SELECT count(*)=3 FROM agent_helper_messages m
  JOIN agent_steps origin ON (origin.organization,origin.session_id,origin.sequence,origin.run_id)=
    (m.organization,m.parent_session,m.parent_sequence,m.parent_id)
  JOIN agent_steps child ON (child.organization,child.session_id,child.sequence,child.run_id)=
    (m.organization,m.child_session,m.child_sequence,m.child_id)
  WHERE origin.payload_ref=child.payload_ref AND m.address_id=pg_temp.id(21010)
    AND child.kind='user_message' AND m.authority_ref=pg_temp.id(21008)),
  'source pointers survive continuation');
SELECT pg_temp.verify((agent_save_helper_message('red',pg_temp.id(21000),pg_temp.id(401),2,pg_temp.id(21002),
  ROW(pg_temp.id(21110),pg_temp.id(21111),pg_temp.id(21010),pg_temp.id(21112))::agent_scoped_message,
  ROW(pg_current_xact_id(),true,pg_temp.id(21008),'red',pg_temp.id(21000),
    pg_temp.id(21011),pg_temp.id(72),'v2',
    ROW(pg_temp.id(21110),pg_temp.id(21111),pg_temp.id(21010),pg_temp.id(21112))::agent_scoped_message
  )::agent_message_grant,pg_temp.id(21010),pg_temp.id(21015),NULL)).child_id=pg_temp.id(21113),
  'replay returns the child created before acknowledgement loss');
SELECT pg_temp.reject($q$SELECT agent_save_helper_message('red',pg_temp.id(21000),pg_temp.id(401),2,pg_temp.id(21002),
  ROW(pg_temp.id(21110),pg_temp.id(21111),pg_temp.id(21010),pg_temp.id(21222))::agent_scoped_message,
  ROW(pg_current_xact_id(),true,pg_temp.id(21008),'red',pg_temp.id(21000),
    pg_temp.id(21011),pg_temp.id(72),'v2',
    ROW(pg_temp.id(21110),pg_temp.id(21111),pg_temp.id(21010),pg_temp.id(21222))::agent_scoped_message
  )::agent_message_grant,pg_temp.id(21113),pg_temp.id(21114),NULL)$q$,'55000');
SELECT pg_temp.reject('UPDATE agent_helper_messages SET revision=pg_temp.id(200)','23514');
SELECT pg_temp.reject('DELETE FROM agent_helper_messages','23514');
SELECT pg_temp.reject('TRUNCATE agent_helper_messages','23514');
ROLLBACK;
BEGIN;
SELECT agent_use_organization('blue');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_helper_messages),'no message read from another organization');
ROLLBACK;
RESET ROLE;
\echo Verified scoped helper messages, original steps, continuation and redelivery after reconnect

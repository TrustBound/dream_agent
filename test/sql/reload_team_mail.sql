SET ROLE fixture_writer;
BEGIN;
SELECT agent_use_organization('blue');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_team_mail),'mail is isolated across organizations');
SELECT agent_use_organization('red');
CREATE FUNCTION pg_temp.read_mail(n integer, allowed boolean) RETURNS SETOF agent_team_mail LANGUAGE sql AS $$
 SELECT * FROM agent_load_team_mail(pg_temp.team_actor(n),
   ARRAY[pg_temp.grant_mail(n,'read',pg_temp.letter(),allowed)])
$$;
CREATE FUNCTION pg_temp.take_mail(n integer, purpose text, allowed boolean) RETURNS agent_team_deliveries LANGUAGE sql AS $$
 SELECT agent_take_team_mail(pg_temp.team_actor(n),pg_temp.id(26000),
   pg_temp.grant_mail(n,purpose,pg_temp.letter(),allowed))
$$;
SELECT pg_temp.verify((SELECT count(*)=1 AND bool_and(m.sender=pg_temp.id(25010) AND m.recipient=pg_temp.id(25000)
    AND m.source_session=pg_temp.id(25011) AND m.source_sequence=1 AND m.body_ref=pg_temp.id(26014))
  FROM agent_load_team_mail(pg_temp.team_actor(25000),ARRAY[pg_temp.grant_mail(25000,'read',
   ROW(pg_temp.id(26010),pg_temp.id(26011),pg_temp.id(25000),'idle',pg_temp.id(26014),pg_temp.id(25011),1),true)]) m),
   'only the lead receives the authenticated idle report with the exact sender output');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM pg_temp.read_mail(25000,true))
  AND NOT EXISTS(SELECT FROM pg_temp.read_mail(25020,false))
  AND NOT EXISTS(SELECT FROM agent_load_team_mail(pg_temp.team_actor(25020),
    ARRAY[pg_temp.grant_mail(25000,'read',pg_temp.letter(),true)])),
  'a different member, a denied read and a substituted grant disclose no mail');
SELECT pg_temp.reject($q$SELECT FROM pg_temp.read_mail(25030,true)$q$,'55000');
SELECT pg_temp.verify((SELECT count(*)=1 AND bool_and(sender=pg_temp.id(25010)
  AND recipient=pg_temp.id(25020) AND body_ref=pg_temp.id(26002)) FROM pg_temp.read_mail(25020,true)),
  'the authorized recipient rebuilds pending mail on a new connection');
SELECT pg_temp.verify(pg_temp.take_mail(25000,'take',true) IS NULL,'another member cannot consume mail');
SELECT pg_temp.reject($q$SELECT FROM pg_temp.take_mail(25020,'read',true)$q$,'42501');
SELECT pg_temp.reject($q$SELECT FROM pg_temp.take_mail(25020,'take',false)$q$,'42501');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_team_deliveries)
  AND NOT EXISTS(SELECT FROM agent_steps WHERE run_id=pg_temp.id(25020) AND kind='notice')
  AND (SELECT disposition='ready' FROM agent_wakeups WHERE trigger_id=pg_temp.id(26000)),
  'revocation between inspection and consumption leaves the notice pending');
COMMIT;
BEGIN;
SELECT agent_use_organization('red');
SELECT FROM pg_temp.take_mail(25020,'take',true);
ROLLBACK;
BEGIN;
SELECT agent_use_organization('red');
SELECT pg_temp.verify((SELECT count(*)=1 FROM pg_temp.read_mail(25020,true)),
  'rollback restores pending delivery');
SELECT pg_temp.verify((pg_temp.take_mail(25020,'take',true)).recipient_sequence=2,
  'record delivery at the correct recipient journal position');
COMMIT;
BEGIN;
SELECT agent_use_organization('red');
SELECT pg_temp.verify(pg_temp.take_mail(25020,'take',true) IS NULL
  AND NOT EXISTS(SELECT FROM pg_temp.read_mail(25020,true)),
  'consumption does not repeat after commit');
SELECT pg_temp.verify((SELECT count(*)=1 AND bool_and(s.kind='notice' AND s.payload_ref=m.body_ref
      AND s.run_id=m.recipient AND w.disposition='consumed' AND w.claimed_generation=2)
  FROM agent_team_mail m JOIN agent_team_deliveries d USING (organization,action_ref,recipient)
    JOIN agent_steps s ON (s.organization,s.session_id,s.sequence)=(d.organization,d.recipient_session,d.recipient_sequence)
    JOIN agent_wakeups w ON (w.organization,w.trigger_id,w.target_id)=(m.organization,m.action_ref,m.recipient)),
  'the recipient journal entry and wake-up disposition are committed together');
SELECT FROM agent_finish_step('red',pg_temp.id(25020),pg_temp.id(401),2,2,NULL,'{}','{}','{}','{}');
SELECT pg_temp.reject($q$DELETE FROM agent_team_mail$q$,'23514');
SELECT pg_temp.reject($q$UPDATE agent_team_deliveries SET recipient_sequence=1$q$,'23514');
COMMIT;
RESET ROLE;
\echo Verified team mail replay, sender attribution and revocation

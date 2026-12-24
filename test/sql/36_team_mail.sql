SET ROLE fixture_migrator;
SELECT pg_temp.verify((SELECT array_agg(version) FROM agent_schema_version)=ARRAY[36],
  'team mailbox schema version');
SELECT pg_temp.verify(row_security_active('agent_team_mail') AND row_security_active('agent_team_deliveries'),
  'team mail isolation for the table owner');
GRANT SELECT,INSERT,UPDATE,DELETE ON agent_team_mail,agent_team_deliveries TO fixture_writer;
RESET ROLE;

SET ROLE fixture_writer;
BEGIN;
SELECT agent_use_organization('red');
CREATE FUNCTION pg_temp.post(letter agent_team_letter) RETURNS agent_team_mail LANGUAGE sql AS $$
 SELECT agent_save_team_mail(pg_temp.team_actor(25010),letter,pg_temp.grant_mail(25010,'send',letter,true))
$$;
CREATE FUNCTION pg_temp.report(recipient integer, source integer, payload integer)
RETURNS agent_team_letter LANGUAGE sql AS $$
 SELECT ROW(pg_temp.id(26010),pg_temp.id(26011),pg_temp.id(recipient),'idle',
   pg_temp.id(payload),pg_temp.id(source+1),1)::agent_team_letter
$$;
SELECT FROM agent_start_step('red',pg_temp.id(25010),pg_temp.id(401),2,'model_call',NULL,NULL,pg_temp.id(26012),'{}');
SELECT FROM agent_start_step('red',pg_temp.id(25020),pg_temp.id(401),2,'model_call',NULL,NULL,pg_temp.id(26013),'{}');
CREATE TEMP TABLE stale_mail AS SELECT pg_temp.grant_mail(25010,'send',pg_temp.letter(),true) AS basis;
COMMIT;

BEGIN;
SELECT agent_use_organization('red');
SELECT pg_temp.reject($q$SELECT FROM pg_temp.post(pg_temp.report(25000,25010,26014))$q$,'23514');
SELECT FROM agent_finish_step('red',pg_temp.id(25010),pg_temp.id(401),2,1,pg_temp.id(26014),'{}','{}','{}','{}');
SELECT FROM agent_finish_step('red',pg_temp.id(25020),pg_temp.id(401),2,1,pg_temp.id(26015),'{}','{}','{}','{}');
SELECT pg_temp.reject($q$SELECT FROM pg_temp.post(pg_temp.report(25020,25010,26014))$q$,'23514');
SELECT pg_temp.reject($q$SELECT FROM pg_temp.post(pg_temp.report(25000,25020,26015))$q$,'23514');
SELECT pg_temp.reject($q$SELECT FROM pg_temp.post(pg_temp.report(25000,25010,26015))$q$,'23514');
SELECT pg_temp.reject($q$SELECT FROM agent_save_team_mail(pg_temp.team_actor(25010),pg_temp.letter(),
  (SELECT basis FROM stale_mail))$q$,'42501');
SELECT pg_temp.reject($q$SELECT FROM agent_save_team_mail(pg_temp.team_actor(25010),pg_temp.letter(),
  pg_temp.grant_mail(25010,'send',pg_temp.letter(),false))$q$,'42501');
SELECT pg_temp.reject($q$SELECT FROM agent_save_team_mail(pg_temp.team_actor(25020),pg_temp.letter(),
  pg_temp.grant_mail(25020,'send',pg_temp.letter(),true))$q$,'42501');
SELECT pg_temp.reject($q$SELECT FROM pg_temp.post(ROW(pg_temp.id(26020),pg_temp.id(26021),
  pg_temp.id(25030),'message',pg_temp.id(26022),NULL,NULL))$q$,'55000');
SELECT FROM pg_temp.post(pg_temp.report(25000,25010,26014));
COMMIT;

BEGIN;
SELECT agent_use_organization('red');
SELECT FROM pg_temp.post(pg_temp.letter());
ROLLBACK;

BEGIN;
SELECT agent_use_organization('red');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_team_mail WHERE action_ref=pg_temp.id(26000))
  AND NOT EXISTS(SELECT FROM agent_wakeups WHERE trigger_id=pg_temp.id(26000)),
  'rollback removes both the message and the trigger');
SELECT FROM pg_temp.post(pg_temp.letter());
SELECT FROM pg_temp.post(pg_temp.letter());
SELECT pg_temp.reject($q$SELECT FROM pg_temp.post(ROW(pg_temp.id(26000),pg_temp.id(26021),
  pg_temp.id(25020),'message',pg_temp.id(26002),NULL,NULL))$q$,'55000');
SELECT pg_temp.verify((SELECT count(*)=2 FROM agent_team_mail),'redelivery preserves the original envelope');
COMMIT;
RESET ROLE;

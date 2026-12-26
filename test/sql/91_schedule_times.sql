SET ROLE fixture_migrator;
SELECT pg_temp.verify(row_security_active('agent_schedule_times'),
  'schedule overrides enforce row security on the owner');
GRANT SELECT,INSERT,UPDATE,DELETE ON agent_schedule_times TO fixture_writer;
RESET ROLE;
SET ROLE fixture_writer;
CREATE FUNCTION pg_temp.schedule_edit(action text, hour_value integer, minute_value integer, period numeric)
RETURNS agent_schedule_edit LANGUAGE sql AS $$
  SELECT ROW(action,pg_temp.id(91001),hour_value,minute_value,period)::agent_schedule_edit
$$;
CREATE FUNCTION pg_temp.schedule_basis(proposed agent_schedule_edit, who text, operation text, verdict text)
RETURNS agent_schedule_authority LANGUAGE sql AS $$
  SELECT ROW(agent_lock_rules(true),ROW(who,'lee',NULL,ARRAY[]::uuid[])::agent_respondent,
    proposed,operation,verdict,pg_temp.id(91002))::agent_schedule_authority
$$;
CREATE FUNCTION pg_temp.schedule_update(proposed agent_schedule_edit, who text, key_id integer)
RETURNS void LANGUAGE sql AS $$
  SELECT agent_apply_schedule_time(proposed,pg_temp.schedule_basis(proposed,who,'change_schedule','allow'),
    pg_temp.id(key_id))
$$;
BEGIN;
SELECT agent_use_organization('red');
CREATE TEMP TABLE prior_cadence AS SELECT pg_temp.schedule_basis(
  pg_temp.schedule_edit('save',21,0,NULL),'red','change_schedule','allow') AS basis;
COMMIT;
BEGIN;
SELECT agent_use_organization('red');
SELECT pg_temp.reject($q$SELECT agent_apply_schedule_time((basis).proposed,basis,pg_temp.id(91003))
  FROM prior_cadence$q$,'40001');
SELECT pg_temp.reject($q$SELECT pg_temp.schedule_update(pg_temp.schedule_edit('save',21,0,NULL),'blue',91003)$q$,'42501');
SELECT pg_temp.reject($q$SELECT agent_apply_schedule_time(edit,
  pg_temp.schedule_basis(edit,'red','change_rules','allow'),pg_temp.id(91003))
  FROM pg_temp.schedule_edit('save',21,0,NULL) edit$q$,'42501');
SELECT pg_temp.reject($q$SELECT agent_apply_schedule_time(edit,
  pg_temp.schedule_basis(edit,'red','change_schedule','deny'),pg_temp.id(91003))
  FROM pg_temp.schedule_edit('save',21,0,NULL) edit$q$,'42501');
SELECT pg_temp.reject($q$SELECT agent_apply_schedule_time(edit,
  pg_temp.schedule_basis(edit,'red','change_schedule','ask'),pg_temp.id(91003))
  FROM pg_temp.schedule_edit('save',21,0,NULL) edit$q$,'42501');
SELECT pg_temp.reject($q$SELECT agent_apply_schedule_time(pg_temp.schedule_edit('delete',NULL,NULL,NULL),
  pg_temp.schedule_basis(pg_temp.schedule_edit('save',21,0,NULL),'red','change_schedule','allow'),
  pg_temp.id(91003))$q$,'42501');
SELECT pg_temp.reject($q$SELECT pg_temp.schedule_update(pg_temp.schedule_edit('save',0,NULL,NULL),'red',91003)$q$,'23514');
SELECT pg_temp.reject($q$SELECT pg_temp.schedule_update(pg_temp.schedule_edit('save',0,0,1000),'red',91003)$q$,'23514');
SELECT pg_temp.reject($q$SELECT pg_temp.schedule_update(pg_temp.schedule_edit('save',NULL,NULL,0),'red',91003)$q$,'23514');
SELECT pg_temp.reject($q$SELECT pg_temp.schedule_update(pg_temp.schedule_edit('save',NULL,NULL,1001),'red',91003)$q$,'23514');
SELECT pg_temp.reject($q$SELECT pg_temp.schedule_update(pg_temp.schedule_edit('delete',0,0,NULL),'red',91003)$q$,'22023');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_schedule_times),'refused writes leave the code cadence active');
SELECT pg_temp.schedule_update(pg_temp.schedule_edit('save',21,0,NULL),'red',91003);
SELECT pg_temp.reject($q$SELECT pg_temp.schedule_update(pg_temp.schedule_edit('save',NULL,NULL,1000),'red',91003)$q$,'23505');
SELECT pg_temp.verify(EXISTS(SELECT FROM agent_schedule_times WHERE daily_hour=21 AND daily_minute=0
  AND period_ns IS NULL),'failed audit rolls back a cadence replacement');
SELECT agent_use_organization('blue');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_schedule_times),'other organization starts without override');
SELECT pg_temp.schedule_update(pg_temp.schedule_edit('save',0,0,NULL),'blue',91004);
SELECT pg_temp.schedule_update(pg_temp.schedule_edit('save',NULL,NULL,1000),'blue',91005);
COMMIT;
BEGIN;
SELECT agent_use_organization('red');
SELECT pg_temp.schedule_update(pg_temp.schedule_edit('delete',NULL,NULL,NULL),'red',91006);
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_schedule_times),'removal restores the code cadence');
SELECT pg_temp.verify((SELECT array_agg(event ORDER BY id) FROM agent_audit
  WHERE actor='lee' AND target=pg_temp.id(91001)::text AND detail_ref=pg_temp.id(91002))=
  ARRAY['schedule.save','schedule.delete'],'durable scoped save and delete evidence');
SELECT agent_use_organization('blue');
SELECT pg_temp.verify(EXISTS(SELECT FROM agent_schedule_times WHERE schedule_ref=pg_temp.id(91001)
  AND period_ns=1000 AND daily_hour IS NULL AND daily_minute IS NULL),'unrelated interval survives removal');
COMMIT;
RESET ROLE;

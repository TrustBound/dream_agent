--- migration:up
-- Store just the cadence. The trusted adapter resolves the original schedule
-- reference and supplies the topic, message builder and audience from code.
CREATE TABLE agent_schedule_times (
  organization text NOT NULL,
  schedule_ref uuid NOT NULL,
  daily_hour integer,
  daily_minute integer,
  period_ns numeric,
  PRIMARY KEY (organization,schedule_ref),
  CONSTRAINT agent_schedule_cadence CHECK (
    (daily_hour IS NOT NULL AND daily_minute IS NOT NULL AND period_ns IS NULL
      AND daily_hour BETWEEN 0 AND 23 AND daily_minute BETWEEN 0 AND 59)
    OR (daily_hour IS NULL AND daily_minute IS NULL AND period_ns IS NOT NULL
      AND period_ns > 0 AND mod(period_ns,1000)=0)
  )
);
ALTER TABLE agent_schedule_times ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_schedule_times FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_schedule_times
  USING (organization = NULLIF(current_setting('dream_agent.organization',true),''));

CREATE TYPE agent_schedule_edit AS (
  action text, schedule_ref uuid, daily_hour integer, daily_minute integer, period_ns numeric
);
CREATE TYPE agent_schedule_authority AS (
  snapshot agent_rule_snapshot, caller agent_respondent, proposed agent_schedule_edit,
  operation text, verdict text, authority_ref uuid
);

-- The application resolves current membership, the registered schedule and
-- ChangeSchedule inside this same transaction under the organization rule lock.
-- A client must never construct the authority argument or supply its tenant.
CREATE FUNCTION agent_apply_schedule_time(
  change agent_schedule_edit, basis agent_schedule_authority, event_key uuid
) RETURNS void LANGUAGE plpgsql VOLATILE SECURITY INVOKER AS $body$
DECLARE
  tenant text := NULLIF(current_setting('dream_agent.organization',true),'');
  caller agent_respondent := basis.caller;
BEGIN
  IF tenant IS NULL OR caller.organization IS DISTINCT FROM tenant
     OR caller.submitter IS NULL OR caller.authority_agent_ref IS NOT NULL
     OR caller.agent_refs IS NULL OR array_position(caller.agent_refs,NULL) IS NOT NULL
     OR basis.authority_ref IS NULL OR basis.operation IS DISTINCT FROM 'change_schedule'
     OR basis.verdict IS DISTINCT FROM 'allow' OR basis.proposed IS DISTINCT FROM change THEN
    RAISE EXCEPTION 'ChangeSchedule authority unavailable' USING ERRCODE='42501';
  END IF;
  IF basis.snapshot IS DISTINCT FROM agent_lock_rules(true) THEN
    RAISE EXCEPTION 'Rule snapshot changed' USING ERRCODE='40001';
  END IF;
  IF change.action='save' THEN
    INSERT INTO agent_schedule_times(organization,schedule_ref,daily_hour,daily_minute,period_ns)
      VALUES(tenant,change.schedule_ref,change.daily_hour,change.daily_minute,change.period_ns)
    ON CONFLICT (organization,schedule_ref) DO UPDATE SET
      daily_hour=excluded.daily_hour,daily_minute=excluded.daily_minute,period_ns=excluded.period_ns;
  ELSIF change.action='delete' AND change.schedule_ref IS NOT NULL AND change.daily_hour IS NULL
     AND change.daily_minute IS NULL AND change.period_ns IS NULL THEN
    DELETE FROM agent_schedule_times WHERE organization=tenant AND schedule_ref=change.schedule_ref;
  ELSE
    RAISE EXCEPTION 'Invalid schedule edit' USING ERRCODE='22023';
  END IF;
  INSERT INTO agent_audit(organization,id,actor,authority_agent_ref,agent_refs,event,target,outcome,detail_ref)
    VALUES(tenant,event_key,caller.submitter,caller.authority_agent_ref,caller.agent_refs,
      'schedule.'||change.action,change.schedule_ref::text,'applied',basis.authority_ref);
END
$body$;

UPDATE agent_schema_version SET version = 91;

--- migration:down
DROP FUNCTION agent_apply_schedule_time(agent_schedule_edit,agent_schedule_authority,uuid);
DROP TYPE agent_schedule_authority;
DROP TYPE agent_schedule_edit;
DROP TABLE agent_schedule_times;
UPDATE agent_schema_version SET version = 90;

--- migration:end

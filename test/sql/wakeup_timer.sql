BEGIN;
SET LOCAL ROLE fixture_writer;
SET LOCAL dream_agent.organization = 'listener-fixture';
WITH fired AS (
  INSERT INTO agent_timers (organization, id, action, fire_at, fired_at, outcome)
    VALUES ('listener-fixture', pg_temp.id(:trigger), 'wake_run', now(), now(), 'fired')
    RETURNING organization,id,fired_at
)
INSERT INTO agent_wakeups (organization,trigger_id,target_id,cause,disposition,accepted_at)
  SELECT organization,id,target,'timer','ready',fired_at FROM fired
  CROSS JOIN (VALUES (pg_temp.id(6101)),(pg_temp.id(6102))) targets(target);

BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
SELECT pg_temp.verify((SELECT organization='red' AND rule_id=pg_temp.id(18001)
  AND catalog_id=pg_temp.id(18002) AND body::jsonb #>> '{entries,0,operation}'='operate'
  FROM agent_load_rules(agent_lock_rules(false))), 'saved entry restored after reconnect');
SELECT pg_temp.verify((SELECT event='rule.save' AND actor='lee' AND target=pg_temp.id(18001)::text
  AND detail_ref=pg_temp.id(18004) AND agent_refs=ARRAY[pg_temp.id(18003)]
  FROM agent_audit WHERE id=pg_temp.id(18005)), 'actor, path, authority and target recorded');
CREATE FUNCTION pg_temp.edit(change agent_rule_change, event_id integer) RETURNS void LANGUAGE sql AS $$
  SELECT agent_apply_rule(change,ROW(agent_lock_rules(true),
    ROW('red','sam',NULL,'{}')::agent_respondent,change,'allow',pg_temp.id(18007))::agent_rule_authority,
    pg_temp.id(event_id))
$$;
SELECT pg_temp.reject($q$SELECT pg_temp.edit(ROW('delete',pg_temp.id(18001),NULL,NULL),18005)$q$,'23505');
SELECT pg_temp.verify(EXISTS(SELECT FROM agent_load_rules(agent_lock_rules(false))),
  'audit collision rolled back removal');
SAVEPOINT revision;
SELECT pg_temp.edit(ROW('save',pg_temp.id(18001),pg_temp.id(18008),'{"mode":{"type":"needs_rule"},"entries":[]}'),18006);
SELECT pg_temp.verify((SELECT catalog_id=pg_temp.id(18008) FROM agent_load_rules(agent_lock_rules(false))),
  'replacement has its own registration history');
ROLLBACK TO revision;
SELECT pg_temp.verify((SELECT catalog_id=pg_temp.id(18002) FROM agent_load_rules(agent_lock_rules(false))),
  'aborted revision restores the earlier registration');
SELECT pg_temp.edit(ROW('delete',pg_temp.id(18001),NULL,NULL),18006);
SELECT pg_temp.reject($q$SELECT pg_temp.edit(ROW('delete',pg_temp.id(18001),NULL,NULL),18009)$q$,'P0002');
COMMIT;
BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_load_rules(agent_lock_rules(false)))
  AND (SELECT array_agg(event ORDER BY id)=ARRAY['rule.save','rule.delete']
  AND array_agg(actor ORDER BY id)=ARRAY['lee','sam'] FROM agent_audit WHERE target=pg_temp.id(18001)::text),
  'deleted policy stays absent and both events survive');
ROLLBACK;
\echo Verified saved rule recovery, authorization, revision, scoped deletion and lasting audit

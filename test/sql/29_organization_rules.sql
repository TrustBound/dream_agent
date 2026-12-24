SET ROLE fixture_migrator;
SELECT pg_temp.verify((SELECT array_agg(version) FROM agent_schema_version) = ARRAY[29],
  'organization rule schema version');
SELECT pg_temp.verify(row_security_active('agent_rule_sets') AND row_security_active('agent_organization_rules'),
  'both rule tables enforce row security on their owner');
GRANT SELECT,INSERT,UPDATE ON agent_rule_sets TO fixture_writer;
GRANT SELECT,INSERT,UPDATE,DELETE ON agent_organization_rules TO fixture_writer;
RESET ROLE;
SET ROLE fixture_writer;
SELECT pg_temp.reject('SELECT agent_lock_rules(false)','42501');

CREATE FUNCTION pg_temp.edit_rule() RETURNS agent_rule_change LANGUAGE sql AS $$
  SELECT ROW('save',pg_temp.id(18001),pg_temp.id(18002),
    '{"mode":{"type":"needs_rule"},"entries":[{"effect":"deny","operation":"operate","matcher":"editor","conditions":[],"approval":null}]}')::agent_rule_change
$$;
CREATE FUNCTION pg_temp.permission_for_rule(proposed agent_rule_change, verdict text)
RETURNS agent_rule_authority LANGUAGE sql AS $$
  SELECT ROW(agent_lock_rules(true),
    ROW('red','lee',NULL,ARRAY[pg_temp.id(18003)])::agent_respondent,
    proposed,verdict,pg_temp.id(18004))::agent_rule_authority
$$;
BEGIN;
SELECT agent_use_organization('red');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_load_rules(agent_lock_rules(false))),
  'an organization can start without saved entries');
CREATE TEMP TABLE previous_rule_check AS SELECT pg_temp.permission_for_rule(pg_temp.edit_rule(),'allow') AS basis;
COMMIT;

BEGIN;
SELECT agent_use_organization('red');
SELECT pg_temp.reject($q$SELECT agent_apply_rule(pg_temp.edit_rule(),basis,pg_temp.id(18005))
  FROM previous_rule_check$q$,'40001');
SELECT pg_temp.reject($q$SELECT agent_apply_rule(pg_temp.edit_rule(),
  pg_temp.permission_for_rule(pg_temp.edit_rule(),'deny'),pg_temp.id(18005))$q$,'42501');
SELECT pg_temp.reject($q$SELECT agent_apply_rule(pg_temp.edit_rule(),
  pg_temp.permission_for_rule(pg_temp.edit_rule(),'ask'),pg_temp.id(18005))$q$,'42501');
SELECT pg_temp.reject($q$SELECT agent_apply_rule(ROW('delete',pg_temp.id(18001),NULL,NULL),
  pg_temp.permission_for_rule(pg_temp.edit_rule(),'allow'),pg_temp.id(18005))$q$,'42501');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_organization_rules),'blocked edits had no effect');
UPDATE previous_rule_check SET basis=pg_temp.permission_for_rule(pg_temp.edit_rule(),'allow');
SELECT agent_apply_rule(pg_temp.edit_rule(),basis,pg_temp.id(18005)) FROM previous_rule_check;
SELECT pg_temp.reject($q$SELECT agent_apply_rule(pg_temp.edit_rule(),basis,pg_temp.id(18006))
  FROM previous_rule_check$q$,'40001');
SELECT pg_temp.reject($q$SELECT FROM previous_rule_check c,LATERAL agent_load_rules((c.basis).snapshot)$q$,'40001');
SELECT agent_use_organization('blue');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_load_rules(agent_lock_rules(false)))
  AND NOT EXISTS(SELECT FROM agent_audit WHERE id=pg_temp.id(18005)), 'foreign rule and actor hidden');
SELECT pg_temp.reject($q$SELECT agent_apply_rule(pg_temp.edit_rule(),
  pg_temp.permission_for_rule(pg_temp.edit_rule(),'allow'),pg_temp.id(18006))$q$,'42501');
SELECT pg_temp.reject($q$INSERT INTO agent_organization_rules VALUES('red',pg_temp.id(18009),pg_temp.id(18002),'{}')$q$,'42501');
COMMIT;
RESET ROLE;

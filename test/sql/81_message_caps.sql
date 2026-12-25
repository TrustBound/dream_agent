SET ROLE fixture_migrator;
GRANT SELECT,INSERT,UPDATE ON agent_message_usage TO fixture_writer;
GRANT SELECT,INSERT,UPDATE,DELETE ON agent_message_refusals TO fixture_writer;
RESET ROLE;
BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
INSERT INTO agent_sessions(organization,id,created_by) VALUES('red',pg_temp.id(81001),'lee');
INSERT INTO agent_run_trees(organization,root_run_id,generation) VALUES('red',pg_temp.id(81000),0);
INSERT INTO agent_runs(organization,id,session_id,agent_ref,agent_name,definition_version,
  run_version,root_run_id,depth,agent_path,agent_refs,status,started_by,started_by_roles,limits,mode,driver)
VALUES('red',pg_temp.id(81000),pg_temp.id(81001),pg_temp.id(81002),'producer','v1',
  pg_temp.id(81003),pg_temp.id(81000),0,'producer',ARRAY[pg_temp.id(81002)],'running','lee',ARRAY['member'],
  '{"depth":1,"concurrent_agents":2,"message_caps":[{"unit":"publications","count":1}]}','explicit','automatic');
COMMIT;
BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
UPDATE agent_runs SET limits=jsonb_set(limits,'{message_caps}','[{"unit":"publications","count":1}]')
  WHERE organization='red' AND id=pg_temp.id(80000);
SELECT pg_temp.verify(agent_publish_in_window('red','release','after-upgrade','fixed',3600000000000,
  pg_temp.id(81090),'v1',NULL,pg_temp.id(80011),pg_temp.id(80004),pg_temp.id(80000),
  ARRAY[]::agent_ordered_delivery[]) IS NULL,'existing publication consumes the slot');
SELECT pg_temp.verify((SELECT publications=1 AND deliveries=2 FROM agent_message_refusals
  WHERE message_id=pg_temp.id(81090)),'count historical publications and deliveries separately');
CREATE FUNCTION pg_temp.set_caps(policies jsonb) RETURNS void LANGUAGE sql AS $$
  UPDATE agent_runs SET limits=jsonb_set(limits,'{message_caps}',policies)
    WHERE organization='red' AND id=pg_temp.id(81000)
$$;
CREATE FUNCTION pg_temp.publish_capped(k text,n integer,recipients integer) RETURNS uuid LANGUAGE sql AS $$
  SELECT agent_publish_in_window('red','capped',k,'fixed',3600000000000,pg_temp.id(n),'v1',NULL,
    pg_temp.id(81004),pg_temp.id(81002),pg_temp.id(81000),
    ARRAY(SELECT ROW(pg_temp.id(n+i),pg_temp.id(81100+i),NULL,pg_temp.id(81005))::agent_ordered_delivery
      FROM generate_series(1,recipients) i))
$$;
SELECT pg_temp.set_caps('[{"unit":"publications","count":0}]');
SELECT pg_temp.reject($q$SELECT pg_temp.publish_capped('zero',81010,1)$q$,'23514');
SELECT pg_temp.set_caps('[{"unit":"deliveries","count":-1}]');
SELECT pg_temp.reject($q$SELECT pg_temp.publish_capped('negative',81010,1)$q$,'23514');
SELECT pg_temp.set_caps('[{"unit":"no_publications"}]');
SELECT pg_temp.verify(pg_temp.publish_capped('none',81010,0) IS NULL,'block publications without recipients');
SELECT pg_temp.set_caps('[{"unit":"no_deliveries"}]');
SELECT pg_temp.verify(pg_temp.publish_capped('empty',81020,0)=pg_temp.id(81020),'no delivery slots needed');
SELECT pg_temp.verify(pg_temp.publish_capped('blocked',81030,1) IS NULL,'block deliveries explicitly');
SELECT pg_temp.set_caps('[{"unit":"deliveries","count":2},{"unit":"publications","count":2}]');
SELECT pg_temp.verify(pg_temp.publish_capped('batch',81040,3) IS NULL,'full fan-out refused');
SELECT pg_temp.verify((SELECT policy->>'unit'='deliveries' AND publications=1 AND deliveries=0
  AND proposed_deliveries=3 FROM agent_message_refusals WHERE message_id=pg_temp.id(81040))
  AND NOT EXISTS(SELECT FROM agent_deliveries WHERE message_id=pg_temp.id(81040))
  AND NOT EXISTS(SELECT FROM agent_wakeups WHERE trigger_id=pg_temp.id(81040)),
  'record the reason and preserve all remaining slots');
SELECT pg_temp.verify(pg_temp.publish_capped('batch',81050,2)=pg_temp.id(81050),'refusal does not anchor a window');
SELECT pg_temp.verify(pg_temp.publish_capped('batch',81060,2)=pg_temp.id(81050),'duplicate uses no slots');
SELECT pg_temp.verify(pg_temp.publish_capped('batch',81040,3) IS NULL,'recover prior refusal before deduplication');
SELECT pg_temp.verify(pg_temp.publish_capped('last',81070,0) IS NULL,'publication slots exhausted');
SELECT pg_temp.verify((SELECT publications=2 AND deliveries=2 FROM agent_message_usage
  WHERE root_run_id=pg_temp.id(81000)),'both committed totals are exact');
SELECT pg_temp.reject('DELETE FROM agent_message_refusals WHERE message_id=pg_temp.id(81040)','23514');
ROLLBACK;

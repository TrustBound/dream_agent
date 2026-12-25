GRANT SELECT,UPDATE ON agent_deliveries,agent_sessions TO agent_runtime;
GRANT SELECT ON agent_session_inputs TO agent_runtime;
GRANT SELECT,INSERT ON agent_input_processing TO agent_runtime;
BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
INSERT INTO agent_sessions(organization,id,created_by,input_order)
  VALUES ('red',pg_temp.id(79000),'lee','shared');
SELECT agent_lock_publication('red','updates','delivery');
SELECT agent_save_ordered_publication('red','updates','delivery',NULL,pg_temp.id(79001),
  'v1',NULL,pg_temp.id(79002),pg_temp.id(79003),NULL,
  ARRAY[ROW(pg_temp.id(79004),pg_temp.id(79005),pg_temp.id(79000),pg_temp.id(79006))::agent_ordered_delivery]);
COMMIT;
BEGIN;
SET LOCAL ROLE agent_runtime;
SELECT agent_use_runtime_scope();
CREATE FUNCTION pg_temp.launch(x xid8, permitted boolean) RETURNS uuid LANGUAGE sql AS $$
  SELECT agent_start_delivery(ROW(x,permitted,pg_temp.id(79007),'red',pg_temp.id(79001),
    pg_temp.id(79004),pg_temp.id(79005),pg_temp.id(79000),pg_temp.id(79008),pg_temp.id(79009),
    'v1','receiver','lee',ARRAY['member'],'{}','explicit')::agent_delivery_start)
$$;
SELECT pg_temp.reject('SELECT pg_temp.launch(pg_current_xact_id(),false)','42501');
SELECT pg_temp.reject('SELECT pg_temp.launch(NULL,true)','42501');
SELECT pg_temp.verify(pg_temp.launch(pg_current_xact_id(),true)=pg_temp.id(79008),'provisional binding');
ROLLBACK;

-- Independent source lanes may progress, while shared ordering and earlier
-- work from the same source must hold the delivery until that work is taken.
BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
INSERT INTO agent_sessions(organization,id,created_by,input_order)
  SELECT 'red',pg_temp.id(n),'lee',CASE WHEN n=79100 THEN 'shared' ELSE 'per_source' END
  FROM unnest(ARRAY[79100,79200,79300]) n;
SELECT agent_accept_input('red',pg_temp.id(n),pg_temp.id(n+8),pg_temp.id(n+9))
  FROM unnest(ARRAY[79100,79200,79300]) n;
SELECT agent_lock_publication('red','updates','lanes');
SELECT agent_save_ordered_publication('red','updates','lanes',NULL,pg_temp.id(79101),
  'v1',NULL,pg_temp.id(79102),pg_temp.id(79103),NULL,
  ARRAY(SELECT ROW(pg_temp.id(n+4),pg_temp.id(n+5),pg_temp.id(n),
      pg_temp.id(CASE WHEN n=79200 THEN n+8 ELSE n+6 END))::agent_ordered_delivery
      FROM unnest(ARRAY[79100,79200,79300]) n));
COMMIT;
BEGIN;
SET LOCAL ROLE agent_runtime;
SELECT agent_use_runtime_scope();
CREATE FUNCTION pg_temp.lane(n integer) RETURNS uuid LANGUAGE sql AS $$
  SELECT agent_start_delivery(ROW(pg_current_xact_id(),true,pg_temp.id(79007),'red',pg_temp.id(79101),
    pg_temp.id(n+4),pg_temp.id(n+5),pg_temp.id(n),pg_temp.id(n+10),pg_temp.id(n+11),
    'v1','receiver','lee',ARRAY['member'],'{}','explicit')::agent_delivery_start)
$$;
SELECT pg_temp.verify(pg_temp.lane(79100) IS NULL,'shared holds later work');
SELECT pg_temp.verify(pg_temp.lane(79200) IS NULL,'same source holds later work');
SELECT pg_temp.verify(pg_temp.lane(79300)=pg_temp.id(79310),'independent source proceeds');
SELECT pg_temp.verify((SELECT count(*)=2 FROM agent_wakeups WHERE trigger_id=pg_temp.id(79101)
  AND disposition='ready'),'blocked deliveries retain their wakes');
SELECT agent_record_processing('red',pg_temp.id(79100),1,'started');
SELECT pg_temp.verify(pg_temp.lane(79100)=pg_temp.id(79110),'shared proceeds after predecessor');
ROLLBACK;

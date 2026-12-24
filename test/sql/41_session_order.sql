SET ROLE fixture_migrator;
SELECT pg_temp.verify((SELECT array_agg(version) FROM agent_schema_version)=ARRAY[41],
  'session ordering schema version');
RESET ROLE;
BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
INSERT INTO agent_sessions(organization,id,created_by) VALUES('red',pg_temp.id(31000),'lee');
INSERT INTO agent_sessions(organization,id,created_by,input_order,active_agent)
  VALUES('red',pg_temp.id(31001),'lee','shared',pg_temp.id(31003)),
        ('red',pg_temp.id(31002),'lee','per_source',pg_temp.id(31003));
SELECT pg_temp.verify((SELECT count(*)=2 FROM agent_sessions
  WHERE id IN (pg_temp.id(31000),pg_temp.id(31001)) AND input_order='shared'),
  'omitted and explicit shared order agree');
SELECT pg_temp.reject($q$INSERT INTO agent_sessions(organization,id,created_by,input_order)
  VALUES('red',pg_temp.id(31005),'lee',NULL)$q$,'23502');
SELECT pg_temp.reject($q$UPDATE agent_sessions SET active_agent=pg_temp.id(31004),input_order='shared'
  WHERE id=pg_temp.id(31002)$q$,'23514');
SELECT pg_temp.verify((SELECT active_agent=pg_temp.id(31003) AND input_order='per_source'
  FROM agent_sessions WHERE id=pg_temp.id(31002)), 'failed handoff makes no partial change');
UPDATE agent_sessions SET active_agent=pg_temp.id(31004)
  WHERE id IN (pg_temp.id(31001),pg_temp.id(31002));
COMMIT;

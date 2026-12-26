SET ROLE fixture_writer;
BEGIN;
SELECT agent_use_organization('red');
INSERT INTO agent_definitions VALUES('red',pg_temp.id(20003),'replacement',pg_temp.id(98000));
SELECT pg_temp.reject('SELECT pg_temp.migrate_pause(20024,98001,98002,1,true,20010)','55000');
SELECT pg_temp.reject('SELECT pg_temp.migrate_pause(20009,98001,98002,2,true,20010)','55000');
SELECT pg_temp.reject('SELECT pg_temp.migrate_pause(20024,98001,98002,2,false,20010)','55000');
SELECT pg_temp.reject('SELECT pg_temp.migrate_pause(20024,98001,98002,2,true,210)','23503');
SELECT pg_temp.verify((SELECT run_version=pg_temp.id(20024) AND status='waiting'
 FROM agent_runs WHERE id=pg_temp.id(20000))
 AND NOT EXISTS(SELECT FROM agent_definition_transitions WHERE id=pg_temp.id(98002))
 AND NOT EXISTS(SELECT FROM agent_definition_pins WHERE run_version=pg_temp.id(98001))
 AND NOT EXISTS(SELECT FROM agent_definition_receipts WHERE transition_id=pg_temp.id(98002)),
 'a failed approval link rolls back the binding, transition, pin and receipt');
COMMIT;
RESET ROLE;

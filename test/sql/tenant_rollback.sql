-- Recycle one physical connection across tenants, then verify the commit
-- independently in a fresh backend. No pgvector installation is required.
BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('blue');
INSERT INTO agent_content_bodies VALUES
 ('blue',pg_temp.id(99401),'blue original'),('blue',pg_temp.id(99403),'blue only');
COMMIT;

BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
SELECT pg_temp.verify(row_security_active('agent_content_sources')
 AND row_security_active('agent_audit') AND row_security_active('agent_content_bodies'),
 'the active role is subject to tenant policies');
INSERT INTO agent_content_bodies VALUES
 ('red',pg_temp.id(99401),'removed passage'),('red',pg_temp.id(99402),'independent');
INSERT INTO agent_audit(id,organization,actor,agent_refs,event,target,outcome,detail_ref)
 VALUES(pg_temp.id(99404),'red','writer','{}','memory.saved','passage','saved',pg_temp.id(99401));
-- The first row would succeed alone. The second row points outside red.
SELECT pg_temp.reject($q$INSERT INTO agent_content_sources VALUES
 ('red',pg_temp.id(99402),pg_temp.id(99401)),
 ('red',pg_temp.id(99402),pg_temp.id(99403))$q$,'23503');
SELECT pg_temp.reject($q$INSERT INTO agent_content_bodies VALUES
 ('red',pg_temp.id(99405),'first'),('blue',pg_temp.id(99406),'second')$q$,'42501');
SELECT pg_temp.reject($q$SELECT agent_restore_removal(ROW('blue',pg_temp.id(99401),now()))$q$,'55000');
SELECT agent_restore_removal(ROW('red',pg_temp.id(99401),now()));
COMMIT;

BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('blue');
SELECT pg_temp.verify((SELECT convert_from(body,'UTF8')='blue original' FROM agent_content_bodies
 WHERE reference=pg_temp.id(99401)) AND NOT EXISTS(SELECT FROM agent_audit WHERE id=pg_temp.id(99404))
 AND NOT EXISTS(SELECT FROM agent_content_records WHERE reference=pg_temp.id(99406))
 AND NOT EXISTS(SELECT FROM agent_content_removals WHERE reference=pg_temp.id(99401)),
 'rebound connection reads only its original body and no rejected write');
COMMIT;

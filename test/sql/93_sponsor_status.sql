SET ROLE fixture_migrator;
SELECT pg_temp.verify(row_security_active('agent_sponsor_status'),
  'independent start status is scoped even for the table owner');
GRANT SELECT,INSERT,UPDATE(status,changed_by_event) ON agent_sponsor_status TO fixture_writer;
RESET ROLE;

SET ROLE fixture_writer;
BEGIN;
SELECT agent_use_organization('red');
INSERT INTO agent_sponsor_status(organization,agent_ref,status) VALUES('red',pg_temp.id(93001),'enabled');
SELECT pg_temp.verify(agent_lock_sponsor_status('red',pg_temp.id(93001))='enabled','explicit initial status');
SELECT pg_temp.reject($q$SELECT agent_lock_sponsor_status('red',pg_temp.id(93002))$q$,'42501');
CREATE FUNCTION pg_temp.change_request(person text, operation text) RETURNS agent_sponsor_change
LANGUAGE sql AS $$
  SELECT ROW('red',pg_temp.id(93001),'v1',person,operation)::agent_sponsor_change
$$;
CREATE FUNCTION pg_temp.sponsor_basis(change agent_sponsor_change, verdict text) RETURNS agent_sponsor_authority
LANGUAGE sql AS $$
  SELECT ROW(pg_current_xact_id(),change.person,change,verdict,pg_temp.id(93003))::agent_sponsor_authority
$$;
CREATE TEMPORARY TABLE earlier AS SELECT pg_temp.sponsor_basis(pg_temp.change_request('alex','suspend'),'allow') AS proof;
COMMIT;
BEGIN;
SELECT agent_use_organization('red');
SELECT pg_temp.reject($q$SELECT agent_save_sponsor_change(pg_temp.change_request('alex','suspend'),
  proof,pg_temp.id(93004)) FROM earlier$q$,'42501');
SELECT pg_temp.reject($q$SELECT agent_save_sponsor_change(pg_temp.change_request('lee','suspend'),
  pg_temp.sponsor_basis(pg_temp.change_request('alex','suspend'),'allow'),pg_temp.id(93004))$q$,'42501');
SELECT pg_temp.reject($q$SELECT agent_save_sponsor_change(pg_temp.change_request('alex','restore'),
  pg_temp.sponsor_basis(pg_temp.change_request('alex','suspend'),'allow'),pg_temp.id(93004))$q$,'42501');
SELECT pg_temp.reject($q$SELECT agent_save_sponsor_change(pg_temp.change_request('alex','other'),
  pg_temp.sponsor_basis(pg_temp.change_request('alex','other'),'allow'),pg_temp.id(93004))$q$,'42501');
SELECT pg_temp.verify(agent_save_sponsor_change(pg_temp.change_request('alex','suspend'),
  pg_temp.sponsor_basis(pg_temp.change_request('alex','suspend'),'allow'),pg_temp.id(93004))='suspended',
  'a current sponsor suspends the agent');
ROLLBACK;

BEGIN;
SELECT agent_use_organization('red');
SELECT pg_temp.verify(agent_lock_sponsor_status('red',pg_temp.id(93001))='enabled' AND
  NOT EXISTS(SELECT FROM agent_audit WHERE id=pg_temp.id(93004)),'rollback restores both status and audit');
SELECT agent_use_organization('blue');
INSERT INTO agent_sponsor_status(organization,agent_ref,status) VALUES('blue',pg_temp.id(93001),'suspended');
SELECT pg_temp.reject($q$SELECT agent_lock_sponsor_status('red',pg_temp.id(93001))$q$,'42501');
SELECT pg_temp.reject($q$SELECT agent_save_sponsor_change(pg_temp.change_request('alex','suspend'),
  pg_temp.sponsor_basis(pg_temp.change_request('alex','suspend'),'allow'),pg_temp.id(93004))$q$,'42501');
COMMIT;
RESET ROLE;

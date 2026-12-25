SET ROLE fixture_migrator;
SELECT pg_temp.verify(row_security_active('agent_mcp_sign_ins'),'sign-in table owner follows row policies');
GRANT SELECT, INSERT, UPDATE(consumed_in) ON agent_mcp_sign_ins TO fixture_credentials;
RESET ROLE;
BEGIN;
SET LOCAL ROLE fixture_credentials;
SELECT agent_use_mcp_principal('red','lee');
INSERT INTO agent_mcp_sign_ins(organization,account,sign_in_id,browser_session,binding_ref,payload_ref)
  VALUES ('red','lee',pg_temp.id(47000),pg_temp.id(47001),pg_temp.id(47002),pg_temp.id(47003));
CREATE TEMP TABLE prior_state AS SELECT pg_temp.state_check() AS proof;
COMMIT;
BEGIN;
SET LOCAL ROLE fixture_credentials;
SELECT agent_use_mcp_principal('red','lee');
SELECT pg_temp.reject('SELECT agent_consume_mcp_state(proof) FROM prior_state','42501');
DO $$
DECLARE
  proof agent_mcp_state_check;
BEGIN
  proof := pg_temp.state_check(); proof.verified := false;
  BEGIN
    PERFORM agent_consume_mcp_state(proof);
    RAISE EXCEPTION 'accepted unverified browser state';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  PERFORM pg_temp.reject($q$UPDATE agent_mcp_sign_ins SET payload_ref=pg_temp.id(47004)$q$,'42501');
  PERFORM pg_temp.verify(agent_consume_mcp_state(pg_temp.state_check())=pg_temp.id(47000),'state consumption');
END
$$;
ROLLBACK;
BEGIN;
SET LOCAL ROLE fixture_credentials;
SELECT agent_use_mcp_principal('red','other');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_mcp_sign_ins),'other account cannot see pending state');
SELECT pg_temp.reject('SELECT agent_consume_mcp_state(pg_temp.state_check())','55000');
SELECT agent_use_mcp_principal('blue','lee');
SELECT pg_temp.reject('SELECT agent_consume_mcp_state(pg_temp.state_check())','55000');
SELECT agent_use_mcp_principal('red','lee');
SELECT pg_temp.reject('SELECT agent_consume_mcp_state(pg_temp.state_check(47005,47002,47003))','55000');
SELECT pg_temp.reject('SELECT agent_consume_mcp_state(pg_temp.state_check(47001,47005,47003))','55000');
SELECT pg_temp.reject('SELECT agent_consume_mcp_state(pg_temp.state_check(47001,47002,47005))','55000');
SELECT pg_temp.verify((SELECT consumed_in IS NULL FROM agent_mcp_sign_ins),'rolled back claim remains pending');
COMMIT;

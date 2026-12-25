CREATE ROLE fixture_credentials NOSUPERUSER NOBYPASSRLS;
SET ROLE fixture_migrator;
SELECT pg_temp.verify(row_security_active('agent_mcp_credentials'),'credential owner follows row policies');
GRANT SELECT,INSERT,DELETE ON agent_mcp_credentials TO fixture_credentials;
RESET ROLE;
BEGIN;
SET LOCAL ROLE fixture_credentials;
SELECT agent_use_mcp_principal('red','lee');
INSERT INTO agent_mcp_credentials VALUES
  ('red',pg_temp.id(46000),'lee','https://auth.test','https://tools.test/mcp','client',
   agent_mcp_scopes(ARRAY['write','read']),decode('ab01','hex'));
SELECT pg_temp.reject($q$INSERT INTO agent_mcp_credentials VALUES
  ('red',pg_temp.id(46001),'other','https://auth.test','https://tools.test/mcp','client',
   ARRAY['read'],decode('ab02','hex'))$q$,'42501');
SELECT agent_use_mcp_principal('red','other');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_mcp_credentials),'no other account can read a credential');
COMMIT;
BEGIN;
SET LOCAL ROLE fixture_credentials;
SELECT agent_use_mcp_principal('blue','lee');
INSERT INTO agent_mcp_credentials VALUES
  ('blue',pg_temp.id(46000),'lee','https://auth.test','https://tools.test/mcp','client',
   ARRAY['read','write'],decode('ab03','hex'));
COMMIT;
BEGIN;
SET LOCAL ROLE fixture_credentials;
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_mcp_credentials),'pooled connection forgets both scopes');
SELECT agent_use_organization('red');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_mcp_credentials),'organization alone cannot open a credential');
COMMIT;
BEGIN;
SET LOCAL ROLE agent_runtime;
SET LOCAL dream_agent.scope='runtime';
SELECT pg_temp.reject('SELECT FROM agent_mcp_credentials','42501');
COMMIT;

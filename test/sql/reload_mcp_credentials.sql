BEGIN;
SET LOCAL ROLE fixture_credentials;
SELECT agent_use_mcp_principal('red','lee');
SELECT agent_use_organization('blue');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_mcp_credentials),'organization change cannot borrow a prior principal');
SELECT agent_use_mcp_principal('red','lee');
DO $$
DECLARE
  binding agent_mcp_binding := ROW('red','lee','https://auth.test','https://tools.test/mcp',
      'client',ARRAY['write','read','read']);
  credential uuid := pg_temp.id(46000);
  other agent_mcp_binding;
BEGIN
  PERFORM pg_temp.verify(agent_load_mcp_credential(binding,credential)=decode('ab01','hex'),
    'read only the selected sealed credential under the same effective scope set');
  PERFORM pg_temp.verify(agent_load_mcp_credential(binding,pg_temp.id(46001)) IS NULL,'wrong grant');
  other:=binding; other.organization:='blue';
  PERFORM pg_temp.verify(agent_load_mcp_credential(other,credential) IS NULL,'wrong organization');
  other:=binding; other.account:='other';
  PERFORM pg_temp.verify(agent_load_mcp_credential(other,credential) IS NULL,'wrong account');
  other:=binding; other.issuer:='https://auth.test/other';
  PERFORM pg_temp.verify(agent_load_mcp_credential(other,credential) IS NULL,'wrong issuer');
  other:=binding; other.resource:='https://tools.test/other';
  PERFORM pg_temp.verify(agent_load_mcp_credential(other,credential) IS NULL,'wrong resource path');
  other:=binding; other.client_id:='Client';
  PERFORM pg_temp.verify(agent_load_mcp_credential(other,credential) IS NULL,'wrong client');
  other:=binding; other.scopes:=ARRAY['read'];
  PERFORM pg_temp.verify(agent_load_mcp_credential(other,credential) IS NULL,'subset of granted scopes');
  other.scopes:=ARRAY['write','Read'];
  PERFORM pg_temp.verify(agent_load_mcp_credential(other,credential) IS NULL,'scope case matters');
  other.scopes:=ARRAY['read','write','admin'];
  PERFORM pg_temp.verify(agent_load_mcp_credential(other,credential) IS NULL,'wider scopes');
  other.scopes:=NULL;
  PERFORM pg_temp.verify(agent_load_mcp_credential(other,credential) IS NULL,'missing scopes');
END
$$;
COMMIT;
\echo Verified exact MCP credential bindings and isolation after reconnect

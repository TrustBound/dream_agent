--- migration:up
-- The trusted credential adapter authenticates the account and seals tokens
-- with the application key before storage. No shared runtime read policy.
CREATE TYPE agent_mcp_binding AS (
  organization text COLLATE "C", account text COLLATE "C", issuer text COLLATE "C",
  resource text COLLATE "C", client_id text COLLATE "C", scopes text[]
);
CREATE FUNCTION agent_mcp_scopes(items text[]) RETURNS text[]
LANGUAGE sql STRICT IMMUTABLE SECURITY INVOKER AS $$
  SELECT ARRAY(SELECT DISTINCT item COLLATE "C" FROM unnest(items) AS item ORDER BY 1)
$$;
CREATE TABLE agent_mcp_credentials (
  organization text COLLATE "C" NOT NULL,
  credential_id uuid NOT NULL,
  account text COLLATE "C" NOT NULL,
  issuer text COLLATE "C" NOT NULL,
  resource text COLLATE "C" NOT NULL,
  client_id text COLLATE "C" NOT NULL,
  scopes text[] COLLATE "C" NOT NULL,
  sealed bytea NOT NULL,
  PRIMARY KEY (organization,credential_id),
  CHECK (account<>'' AND issuer<>'' AND resource<>'' AND client_id<>''),
  CHECK (scopes=agent_mcp_scopes(scopes) AND array_position(scopes,NULL) IS NULL),
  CHECK (octet_length(sealed)>0)
);
ALTER TABLE agent_mcp_credentials ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_mcp_credentials FORCE ROW LEVEL SECURITY;
CREATE POLICY credential_owner ON agent_mcp_credentials
  USING (organization=NULLIF(current_setting('dream_agent.organization',true),'')
     AND jsonb_build_array(organization,account)::text COLLATE "C" =
         current_setting('dream_agent.mcp_principal',true));
CREATE FUNCTION agent_use_mcp_principal(tenant text, principal text) RETURNS void
LANGUAGE plpgsql SECURITY INVOKER AS $$
BEGIN
  PERFORM agent_use_organization(tenant);
  PERFORM pg_catalog.set_config('dream_agent.mcp_principal',
    jsonb_build_array(tenant,principal)::text,true);
END
$$;

-- Resolve the selected grant only under its exact effective binding.
CREATE FUNCTION agent_load_mcp_credential(binding agent_mcp_binding, credential uuid)
RETURNS bytea LANGUAGE sql STABLE STRICT SECURITY INVOKER AS $$
  SELECT sealed FROM agent_mcp_credentials
    WHERE organization=(binding).organization AND credential_id=credential
      AND account=(binding).account AND issuer=(binding).issuer
      AND resource=(binding).resource AND client_id=(binding).client_id
      AND scopes=agent_mcp_scopes((binding).scopes)
$$;
UPDATE agent_schema_version SET version = 58;

--- migration:down
DROP FUNCTION agent_load_mcp_credential(agent_mcp_binding,uuid);
DROP FUNCTION agent_use_mcp_principal(text,text);
DROP TABLE agent_mcp_credentials;
DROP FUNCTION agent_mcp_scopes(text[]);
DROP TYPE agent_mcp_binding;
UPDATE agent_schema_version SET version = 57;

--- migration:end

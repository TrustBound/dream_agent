--- migration:up
-- Bind one element per current reader, including the accountable actor.
-- No person ID means an agent acting as itself. It owns no person's rows.
CREATE TYPE agent_reader_columns AS (
  organization text, person_id text, roles text[], must_own boolean
);

-- Use in the WHERE clause of the statement that reads or changes rows.
-- A failed or unknown reader match rejects the entire item. This predicate
-- complements the transaction's tenant policy and resource-specific filters.
CREATE FUNCTION agent_visible_to_readers(
  readers agent_reader_columns[], tenant text, owner_id text,
  everyone boolean, permitted_roles text[], only_owner boolean
) RETURNS boolean LANGUAGE sql IMMUTABLE AS $body$
  SELECT coalesce(cardinality(readers)>0,false)
    AND NOT EXISTS (
      SELECT FROM unnest(readers) AS r
      WHERE (
        r.organization=tenant
        AND r.must_own IS NOT NULL
        AND (NOT r.must_own OR r.person_id=owner_id)
        AND (everyone OR permitted_roles && r.roles
          OR (only_owner AND r.person_id=owner_id))
      ) IS NOT TRUE
    )
$body$;

UPDATE agent_schema_version SET version = 25;

--- migration:down
DROP FUNCTION agent_visible_to_readers(agent_reader_columns[],text,text,boolean,text[],boolean);
DROP TYPE agent_reader_columns;
UPDATE agent_schema_version SET version = 24;

--- migration:end

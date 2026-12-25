CREATE FUNCTION pg_temp.revision(child integer, verdict integer, slot text)
RETURNS agent_revision_target LANGUAGE sql AS $$
  SELECT ROW(ROW('red',pg_temp.id(44000),pg_temp.id(44100),pg_temp.id(44101),
    pg_temp.id(72),'measure-v1',pg_temp.id(44104),pg_temp.id(44200),
    '["review/round-1"]',pg_temp.id(verdict),pg_temp.id(44301))::agent_review_target,
    '["writer/round-2"]',slot,pg_temp.id(44400),pg_temp.id(child),pg_temp.id(44402))::agent_revision_target
$$;
CREATE FUNCTION pg_temp.launch(t agent_revision_target, permitted boolean, generation bigint)
RETURNS agent_writer_revisions LANGUAGE sql AS $$
  SELECT agent_start_writer_revision(t,pg_temp.id(403),generation,pg_temp.id(44002),
    ROW(pg_current_xact_id(),permitted,pg_temp.id(44403),t)::agent_revision_grant)
$$;

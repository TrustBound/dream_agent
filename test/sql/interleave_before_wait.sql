BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
-- A remote caller may observe a transition while new session inputs are
-- queued. Never reuse an outbound event position for inbound ordering.
SELECT agent_accept_input('red',pg_temp.id(n),pg_temp.id(89701),pg_temp.id(89711))
  FROM unnest(ARRAY[8911,42001]) n;
SELECT agent_accept_input('red',pg_temp.id(n),pg_temp.id(89702),pg_temp.id(89711))
  FROM unnest(ARRAY[8911,42001]) n;
SELECT agent_accept_input('red',pg_temp.id(n),pg_temp.id(89701),pg_temp.id(89712))
  FROM unnest(ARRAY[8911,42001]) n;
COMMIT;

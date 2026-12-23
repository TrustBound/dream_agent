-- Use the same worker and original generation in both organizations.
CREATE FUNCTION pg_temp.batch_start(tenant text, run_number integer, claim bigint, attempt integer)
RETURNS agent_batch_start LANGUAGE sql AS $$
  SELECT ROW(tenant, pg_temp.id(run_number), pg_temp.id(3031), claim, 'model_call',
             'provider-correlation', NULL, pg_temp.id(attempt + 100),
             ARRAY[ROW(pg_temp.id(attempt), 'example', 'small')::agent_billable_dispatch])::agent_batch_start
$$;

CREATE FUNCTION pg_temp.batch_finish(tenant text, run_number integer, claim bigint,
  step_number bigint, attempt integer, feed integer)
RETURNS agent_batch_finish LANGUAGE sql AS $$
  SELECT ROW(tenant, pg_temp.id(run_number), pg_temp.id(3031), claim, step_number,
    pg_temp.id(attempt + 200),
    ARRAY[ROW(pg_temp.id(attempt + 300), pg_temp.id(attempt), 'answer-' || attempt,
      8, 2, 0, 0, 1, 0, 90, 'catalog', NULL, NULL, NULL)::agent_charge],
    ARRAY[ROW(pg_temp.id(attempt + 400), 'writer', NULL, ARRAY[pg_temp.id(70)],
      'model.returned', 'example', 'ok', NULL)::agent_audit_fact],
    ARRAY[ROW(pg_temp.id(feed), pg_temp.id(attempt + 500), 'checked', 'public',
              NULL, NULL)::agent_feed_fact,
          ROW(pg_temp.id(feed), pg_temp.id(attempt + 600), 'usage', 'diagnostic',
              NULL, NULL)::agent_feed_fact],
    ARRAY[ROW(pg_temp.id(attempt + 700), pg_temp.id(run_number), 'message')::agent_work_target]
  )::agent_batch_finish
$$;


CREATE FUNCTION pg_temp.queued_starts() RETURNS agent_batch_start[] LANGUAGE sql AS $$
  SELECT ARRAY[pg_temp.batch_start('red',3010,1,3103),
               pg_temp.batch_start('blue',3020,2,3104)]
$$;

CREATE FUNCTION pg_temp.queued_finishes() RETURNS agent_batch_finish[] LANGUAGE sql AS $$
  SELECT ARRAY[pg_temp.batch_finish('red',3010,1,2,3102,3040),
               pg_temp.batch_finish('blue',3020,2,1,3101,3040),
               pg_temp.batch_finish('red',3011,1,1,3100,3040)]
$$;

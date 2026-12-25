SET ROLE fixture_migrator;
GRANT SELECT, INSERT, UPDATE ON agent_publication_locks TO fixture_writer;
RESET ROLE;
BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
CREATE FUNCTION pg_temp.publish_fixture(k text, prior uuid, candidate integer, deliveries agent_delivery_target[])
RETURNS uuid LANGUAGE sql AS $$
  SELECT agent_save_publication('red','orders',k,prior,pg_temp.id(candidate),'v1',NULL,
    pg_temp.id(33003),pg_temp.id(33004),NULL,deliveries)
$$;
SELECT pg_temp.reject($q$SELECT pg_temp.publish_fixture('one',NULL,33021,'{}')$q$,'55000');
SELECT agent_lock_publication('red','orders','one');
SELECT pg_temp.verify(pg_temp.publish_fixture('one',NULL,33021,'{}')=pg_temp.id(33021),
  'an explicitly empty subscriber set preserves the publication');
SELECT agent_lock_publication('red','orders','two');
SELECT pg_temp.reject($q$SELECT pg_temp.publish_fixture('two',pg_temp.id(33021),33022,'{}')$q$,'55000');
SELECT pg_temp.reject($q$SELECT pg_temp.publish_fixture('two',NULL,33022,NULL)$q$,'23502');
SELECT pg_temp.verify(pg_temp.publish_fixture('two',NULL,33022,'{}')=pg_temp.id(33022),
  'same payload with a different intentional key');
SELECT agent_lock_publication('red','orders','rollback');
SELECT pg_temp.reject($q$SELECT pg_temp.publish_fixture('rollback',NULL,33030,
  ARRAY[ROW(pg_temp.id(33031),pg_temp.id(33007),NULL)::agent_delivery_target,
        ROW(pg_temp.id(33032),pg_temp.id(33007),NULL)::agent_delivery_target])$q$,'23505');
SELECT agent_use_organization('blue');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_publication_locks WHERE organization='red'),
  'lock rows are tenant isolated');
SELECT pg_temp.reject($q$SELECT agent_lock_publication('red','orders','one')$q$,'42501');
COMMIT;
BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
SELECT pg_temp.reject($q$SELECT pg_temp.publish_fixture('one',pg_temp.id(33021),33022,'{}')$q$,'55000');
COMMIT;

SELECT pg_temp.verify((SELECT count(*)=1 AND bool_and(body IS NULL AND published_at IS NOT NULL)
  FROM pg_temp.events_for('lee',pg_temp.id(33001)))
  AND NOT EXISTS(SELECT FROM pg_temp.events_for('lee',pg_temp.id(33011))),
  'a removed body remains distinct from a duplicate that was never accepted');
SELECT pg_temp.verify((SELECT count(*)=1 AND bool_and(id=pg_temp.id(33001) AND body IS NULL)
  FROM pg_temp.events_for('lee',NULL))
  AND NOT EXISTS(SELECT FROM pg_temp.events_for('lee',pg_temp.id(33021))),
  'the reconnected reader cannot recover an event after its permission was withdrawn');

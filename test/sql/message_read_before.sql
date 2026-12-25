SELECT pg_temp.verify((SELECT count(*)=1 AND bool_and(body='private event')
  FROM pg_temp.events_for('lee',pg_temp.id(33001))), 'the authorized reader sees the original body');
SELECT pg_temp.verify((SELECT count(*)=2 FROM pg_temp.events_for('lee',NULL))
  AND NOT EXISTS(SELECT FROM pg_temp.events_for('sam',NULL))
  AND NOT EXISTS(SELECT FROM pg_temp.events_for('sam',pg_temp.id(33001))),
  'authorization applies to each event before returning content');
SET dream_agent.organization='blue';
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM pg_temp.events_for('lee',NULL)),
  'the same local reader id in another tenant cannot cross the publication boundary');

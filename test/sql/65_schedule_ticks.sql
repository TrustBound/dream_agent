GRANT SELECT,INSERT,UPDATE,DELETE ON agent_schedule_ticks TO fixture_writer;
BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
SELECT pg_temp.verify(agent_plan_tick('red',pg_temp.id(67000),'2024-02-01 08:00+00','digest','v1',
  pg_temp.id(67001))=pg_temp.id(67001),'store the planned instant before dispatch');
SELECT pg_temp.verify(agent_plan_tick('red',pg_temp.id(67000),'2024-02-01 09:00+01','digest','v1',
  pg_temp.id(67002))=pg_temp.id(67001),'a restored schedule keeps the original timer');
SELECT pg_temp.reject($q$SELECT agent_plan_tick('red',pg_temp.id(67000),'2024-02-01 08:00+00',
  'digest','v2',pg_temp.id(67002))$q$,'55000');
SELECT agent_plan_tick('red',pg_temp.id(67000),'2024-02-02 08:00+00','digest','v1',pg_temp.id(67003));
SELECT pg_temp.verify(agent_fire_tick('red',pg_temp.id(67000),'2024-02-02 08:00+00',pg_temp.id(67003),
  'digest','v1',NULL,NULL,NULL,'{}') IS NULL,'skip an organization with no authorized subscriber');
SELECT pg_temp.verify((SELECT fired_at IS NOT NULL AND message_id IS NULL FROM agent_schedule_ticks
  WHERE timer_id=pg_temp.id(67003)),'record the skip without publishing');
SELECT pg_temp.reject($q$SELECT agent_fire_tick('red',pg_temp.id(67000),'2024-02-01 08:00+00',
  pg_temp.id(67001),'digest','v1',NULL,NULL,NULL,NULL)$q$,'23502');
SELECT pg_temp.reject($q$UPDATE agent_schedule_ticks SET fired_at=NULL WHERE timer_id=pg_temp.id(67003)$q$,'23514');
SELECT pg_temp.reject($q$UPDATE agent_schedule_ticks SET topic='other' WHERE timer_id=pg_temp.id(67001)$q$,'23514');
SELECT pg_temp.reject($q$DELETE FROM agent_schedule_ticks WHERE timer_id=pg_temp.id(67003)$q$,'23514');
SELECT agent_plan_tick('red',pg_temp.id(67000),'infinity','digest','v1',pg_temp.id(67004));
SELECT pg_temp.reject($q$SELECT agent_fire_tick('red',pg_temp.id(67000),'infinity',
  pg_temp.id(67004),'digest','v1',NULL,NULL,NULL,'{}')$q$,'55000');
SELECT pg_temp.reject($q$SELECT agent_fire_tick('red',pg_temp.id(67000),'2024-02-01 08:00+00',
  pg_temp.id(67001),'digest','v2',NULL,NULL,NULL,'{}')$q$,'55000');
SELECT pg_temp.reject($q$SELECT agent_fire_tick('red',pg_temp.id(67000),'2024-02-01 08:00+00',
  pg_temp.id(67001),'digest','v1',pg_temp.id(67050),NULL,pg_temp.id(67051),
  ARRAY[ROW(pg_temp.id(67052),pg_temp.id(67009),NULL,pg_temp.id(67053))::agent_ordered_delivery,
        ROW(pg_temp.id(67054),pg_temp.id(67009),NULL,pg_temp.id(67055))::agent_ordered_delivery])$q$,'23505');
SELECT pg_temp.verify((SELECT fired_at IS NULL AND message_id IS NULL FROM agent_schedule_ticks
  WHERE timer_id=pg_temp.id(67001)) AND NOT EXISTS(SELECT FROM agent_topic_messages WHERE id=pg_temp.id(67050))
  AND NOT EXISTS(SELECT FROM agent_wakeups WHERE trigger_id=pg_temp.id(67050)),
  'a duplicate delivery rolls back the full publication and leaves the timer pending');
COMMIT;
BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('blue');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_schedule_ticks),'scope pending ticks');
SELECT pg_temp.reject($q$SELECT agent_fire_tick('red',pg_temp.id(67000),'2024-02-01 08:00+00',
  pg_temp.id(67001),'digest','v1',NULL,NULL,NULL,'{}')$q$,'55000');
SELECT agent_plan_tick('blue',pg_temp.id(67000),'2024-02-01 08:00+00','digest','v1',pg_temp.id(67005));
SELECT pg_temp.verify(agent_fire_tick('blue',pg_temp.id(67000),'2024-02-01 08:00+00',
  pg_temp.id(67005),'digest','v1',pg_temp.id(67006),NULL,pg_temp.id(67007),
  ARRAY[ROW(pg_temp.id(67008),pg_temp.id(67009),NULL,pg_temp.id(67010))::agent_ordered_delivery])
  =pg_temp.id(67006),'the same instant for a distinct authorized organization');
COMMIT;

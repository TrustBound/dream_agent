UPDATE agent_run_trees SET lease_until='-infinity' WHERE root_run_id=pg_temp.id(87010);
SELECT pg_temp.verify((agent_claim_tree('red',pg_temp.id(87010),pg_temp.id(87031),9007199254740993)).generation=2,
 'new owner claims both children');
SELECT agent_start_step('red',pg_temp.id(n),pg_temp.id(87031),2,'notice',NULL,NULL,NULL,'{}')
 FROM unnest(ARRAY[87011,87012]) n;
INSERT INTO agent_content_bodies VALUES ('red',pg_temp.id(87073),'rejected draft'),
 ('red',pg_temp.id(87074),'raw arguments'),('red',pg_temp.id(87075),'checked'),
 ('red',pg_temp.id(87076),'progress');
COMMIT;
BEGIN;
SET LOCAL dream_agent.organization='red';
SELECT agent_finish_step('red',pg_temp.id(87011),pg_temp.id(87031),2,2,NULL,'{}','{}',
 ARRAY[ROW(pg_temp.id(87020),pg_temp.id(87063),'draft','diagnostic',pg_temp.id(87073),NULL)::agent_feed_fact,
       ROW(pg_temp.id(87020),pg_temp.id(87065),'checked','public',pg_temp.id(87075),NULL)::agent_feed_fact],'{}');
COMMIT;
BEGIN;
SET LOCAL dream_agent.organization='red';
SELECT agent_finish_step('red',pg_temp.id(87012),pg_temp.id(87031),2,2,NULL,'{}','{}',
 ARRAY[ROW(pg_temp.id(87020),pg_temp.id(87064),'arguments','diagnostic',pg_temp.id(87074),NULL)::agent_feed_fact,
       ROW(pg_temp.id(87020),pg_temp.id(87066),'progress','public',pg_temp.id(87076),NULL)::agent_feed_fact],'{}');
COMMIT;

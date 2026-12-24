BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('blue');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_workflow_observations),'workflow facts are scoped to the organization');
SELECT agent_use_organization('red');
SELECT pg_temp.verify((SELECT count(*)=5 AND bool_and(s.state='started')
  AND array_agg(o.kind ORDER BY o.sequence)=ARRAY['clock','random','tool','delay','question']
  AND array_agg(s.workflow_key ORDER BY o.sequence)=ARRAY['["observed"]','["sample"]','["write"]','["follow-up"]','["owner"]']
  FROM agent_workflow_observations o JOIN agent_steps s USING(organization,session_id,run_id,sequence)
  WHERE o.run_id=pg_temp.id(24000)), 'preserve the entire committed admission across takeover');
SELECT pg_temp.verify((SELECT timer_id=pg_temp.id(24015) AND wake_at='2026-12-26 11:32:00+00'
  FROM agent_workflow_observations WHERE kind='delay'), 'the timer keeps its absolute due time');
SELECT pg_temp.verify((SELECT decision_id=pg_temp.id(24021) AND d.status='open'
  FROM agent_workflow_observations o JOIN agent_decisions d
    ON (d.organization,d.id,d.run_id)=(o.organization,o.decision_id,o.run_id)
  WHERE o.kind='question'), 'the original question is still waiting');
SELECT pg_temp.verify((SELECT tool_ref=pg_temp.id(24013) AND action_ref=pg_temp.id(24010)
  AND revision=pg_temp.id(24011) FROM agent_workflow_observations WHERE kind='tool'),
  'a pending write retains both the tool and the exact action revision');
SELECT pg_temp.reject($q$UPDATE agent_workflow_observations SET sample_ref=pg_temp.id(24999)$q$,'23514');
SELECT pg_temp.reject($q$DELETE FROM agent_workflow_observations$q$,'23514');
SELECT pg_temp.reject($q$SELECT FROM agent_finish_step('red',pg_temp.id(24000),pg_temp.id(401),2,
  1,pg_temp.id(24005),'{}','{}','{}','{}')$q$,'55000');
SELECT pg_temp.reject($q$SELECT FROM agent_finish_step('red',pg_temp.id(24000),pg_temp.id(403),3,
  2,pg_temp.id(24005),'{}','{}','{}','{}')$q$,'23514');
SELECT FROM agent_finish_step('red',pg_temp.id(24000),pg_temp.id(403),3,1,pg_temp.id(24005),'{}','{}','{}','{}');
SELECT FROM agent_finish_step('red',pg_temp.id(24000),pg_temp.id(403),3,2,pg_temp.id(24007),'{}','{}','{}','{}');
SELECT FROM agent_finish_step('red',pg_temp.id(24000),pg_temp.id(403),3,3,pg_temp.id(24030),'{}','{}','{}','{}');
COMMIT;
BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
SELECT pg_temp.verify((SELECT array_agg(result_ref ORDER BY sequence)
  =ARRAY[pg_temp.id(24005),pg_temp.id(24007),pg_temp.id(24030)]
  FROM agent_steps WHERE run_id=pg_temp.id(24000) AND state='finished'),
  'reuse the original time, random data and reconciled receipt');
SELECT pg_temp.reject($q$SELECT FROM agent_start_workflow_observation('red',pg_temp.id(24000),pg_temp.id(403),3,
  pg_temp.id(24020),'["write"]',pg_temp.id(24012),
  ROW('tool',NULL,NULL,NULL,pg_temp.id(24013),pg_temp.id(24010),pg_temp.id(24011)))$q$,'23505');
COMMIT;
\echo Verified journaled clock, random data, timer, question and tool receipt across takeover and reconnect

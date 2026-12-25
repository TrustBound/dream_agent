SET ROLE fixture_writer;
BEGIN;
SET LOCAL dream_agent.organization='red';
INSERT INTO agent_billable_attempts
  (organization,attempt_id,run_id,session_id,sequence,provider,model,started_at)
SELECT 'red',pg_temp.id(n),pg_temp.id(r),pg_temp.id(r+1),1,'example','small',now()
FROM (VALUES (41001,8120),(41002,8200),(41003,8100),(41004,8200)) v(n,r);
INSERT INTO agent_budgets(organization,id,scope,amount,unit,spend_mode) VALUES
  ('red',pg_temp.id(41100),'tree',1250,'microdollars','reservation'),
  ('red',pg_temp.id(41101),'organization',1250,'microdollars','reservation'),
  ('red',pg_temp.id(41102),'organization',1250,'microdollars','reported_spend');
CREATE FUNCTION pg_temp.charge(n integer) RETURNS agent_budget_charge LANGUAGE sql AS $$
  SELECT ROW(id,scope,amount,unit,spend_mode,1250,NULL)::agent_budget_charge
  FROM agent_budgets WHERE id=pg_temp.id(n)
$$;
SELECT pg_temp.reject($q$SELECT agent_admit_budgets('red',pg_temp.id(41001),pg_temp.id(401),2,'catalog',
  ARRAY[pg_temp.charge(41100)])$q$,'55000');
SELECT pg_temp.reject($q$SELECT agent_admit_budgets('red',pg_temp.id(41003),pg_temp.id(401),3,'catalog',
  ARRAY[pg_temp.charge(41100),ROW(pg_temp.id(41101),'organization',1250,'microdollars',
    'reservation',NULL,NULL)::agent_budget_charge])$q$,'23514');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_exposure WHERE attempt_id=pg_temp.id(41003)),
  'missing bound rolls back earlier reservations');
SELECT pg_temp.reject($q$SELECT agent_admit_budgets('red',pg_temp.id(41003),pg_temp.id(401),3,'catalog',
  ARRAY[pg_temp.charge(41100),pg_temp.charge(41100)])$q$,'23514');
SELECT agent_admit_budgets('red',pg_temp.id(41003),pg_temp.id(401),3,'catalog',ARRAY[pg_temp.charge(41102)]);
SELECT agent_admit_budgets('red',pg_temp.id(41004),pg_temp.id(401),2,'catalog',ARRAY[pg_temp.charge(41102)]);
SELECT pg_temp.verify((SELECT count(*)=2 AND count(outstanding_amount)=0
  FROM agent_exposure WHERE budget_id=pg_temp.id(41102)), 'reported mode holds no bound');
INSERT INTO agent_usage(organization,id,run_id,root_run_id,session_id,sequence,provider,model,
  attempt_id,input_tokens,output_tokens,cache_write_tokens,cache_read_tokens,requests,
  tool_uses,cost_microdollars,price_version)
SELECT organization,pg_temp.id(n+1000),run_id,run_id,session_id,sequence,provider,model,
  attempt_id,10,2,0,0,1,0,1250,'catalog' FROM agent_billable_attempts
  JOIN unnest(ARRAY[41003,41004]) n ON attempt_id=pg_temp.id(n);
SELECT pg_temp.verify((SELECT sum(cost_microdollars)>max(cap_amount)
  FROM agent_usage JOIN agent_exposure USING(organization,attempt_id)
  WHERE budget_id=pg_temp.id(41102)), 'both in-flight reports remain visible above cap');
SELECT pg_temp.reject($q$SELECT agent_admit_budgets('red',pg_temp.id(41001),pg_temp.id(401),3,'catalog',
  ARRAY[pg_temp.charge(41102)])$q$,'23514');
COMMIT;
RESET ROLE;

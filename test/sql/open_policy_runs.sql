SET ROLE fixture_writer;
SET dream_agent.organization='red';
BEGIN;
CREATE TEMPORARY TABLE policy_runs(n integer,uses_case boolean);
INSERT INTO policy_runs VALUES (104000,false),(105000,true),(106000,false),(107000,true);
INSERT INTO agent_sessions(organization,id,created_by,input_order)
  SELECT 'red',pg_temp.id(n+1),'lee','per_source' FROM policy_runs;
INSERT INTO agent_run_trees(organization,root_run_id,owner,generation,lease_until)
  SELECT organization,pg_temp.id(n),owner,generation,lease_until
  FROM agent_run_trees CROSS JOIN policy_runs WHERE organization='red' AND root_run_id=pg_temp.id(8200);
INSERT INTO agent_runs(organization,id,session_id,agent_ref,agent_name,definition_version,
    run_version,root_run_id,depth,agent_path,agent_refs,status,started_by,started_by_roles,
    limits,mode,driver)
  SELECT organization,pg_temp.id(n),pg_temp.id(n+1),agent_ref,agent_name,definition_version,
    pg_temp.id(n+2),pg_temp.id(n),0,agent_path,agent_refs,'running',started_by,started_by_roles,
    limits,mode,driver FROM agent_runs CROSS JOIN policy_runs
    WHERE organization='red' AND id=pg_temp.id(8200);
INSERT INTO agent_feeds(organization,id,root_run_id) SELECT 'red',pg_temp.id(n+4),pg_temp.id(n) FROM policy_runs;

-- Separate runs review the same tool, action and immutable revision.
SELECT FROM policy_runs CROSS JOIN LATERAL agent_open_decision('red',pg_temp.id(n),pg_temp.id(401),2,
    pg_temp.id(n+2),pg_temp.id(n+3),
    ROW(pg_temp.id(n+5),pg_temp.id(n+6),'approval','refund',pg_temp.id(104007),
        pg_temp.id(104008),pg_temp.id(104009),pg_temp.id(104010),
        CASE WHEN NOT uses_case THEN 'reviewer' END,CASE WHEN uses_case THEN 'case' END,
        CASE WHEN uses_case THEN 'v1' END,NULL,pg_temp.id(n+11))::agent_decision_proposal,
    ARRAY[]::agent_decision_timer[],
    ROW(pg_temp.id(n+13),pg_temp.id(n+4),'creator',NULL)::agent_opening_event);
INSERT INTO agent_review_evidence(organization,id,decision_id,reviewed_version,
    review_policy_ref,review_policy_version,action_ref,revision)
  SELECT 'red',pg_temp.id(n+14),pg_temp.id(n+5),pg_temp.id(n+6),'case','v1',
    pg_temp.id(104008),pg_temp.id(104009) FROM policy_runs WHERE uses_case;
COMMIT;

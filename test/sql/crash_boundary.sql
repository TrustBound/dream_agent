BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
INSERT INTO agent_content_bodies VALUES ('red',pg_temp.id(:n+4),'approved payload'),
 ('red',pg_temp.id(:n+5),'confirmed');
INSERT INTO agent_action_revisions VALUES ('red',pg_temp.id(:n+6),pg_temp.id(:n+7),pg_temp.id(:n+4));
INSERT INTO agent_sessions(organization,id,created_by) VALUES ('red',pg_temp.id(:n+1),'lee');
INSERT INTO agent_run_trees(organization,root_run_id,generation) VALUES ('red',pg_temp.id(:n),0);
SELECT agent_claim_tree('red',pg_temp.id(:n),pg_temp.id(:n+3),9007199254740993);
INSERT INTO agent_runs(organization,id,session_id,agent_ref,agent_name,definition_version,
 run_version,root_run_id,depth,agent_path,agent_refs,status,started_by,started_by_roles,limits,mode,driver)
 SELECT organization,pg_temp.id(:n),pg_temp.id(:n+1),pg_temp.id(69004),'worker','v1',
 pg_temp.id(:n+2),pg_temp.id(:n),0,agent_path,ARRAY[pg_temp.id(69004)],'running',
 started_by,started_by_roles,limits,mode,driver FROM agent_runs WHERE organization='red' AND id=pg_temp.id(8100);
COMMIT;

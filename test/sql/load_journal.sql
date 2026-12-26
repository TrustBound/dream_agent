-- A separate fixture namespace keeps this workload independent of other tests.
CREATE OR REPLACE FUNCTION pg_temp.id(n integer) RETURNS uuid LANGUAGE sql IMMUTABLE AS $$
  SELECT ('01940001-0000-7000-8000-' || lpad(n::text, 12, '0'))::uuid
$$;
BEGIN;
SET ROLE fixture_writer;
SET dream_agent.organization = 'load';
INSERT INTO agent_sessions(organization,id,created_by,input_order)
 SELECT 'load',pg_temp.id(i),'writer','shared' FROM generate_series(1,:runs) i;
INSERT INTO agent_run_trees(organization,root_run_id,owner,generation,lease_until)
 SELECT organization,id,pg_temp.id(3031),1,'infinity' FROM agent_sessions;
INSERT INTO agent_runs(organization,id,session_id,agent_ref,agent_name,definition_version,
 run_version,root_run_id,depth,agent_path,agent_refs,status,started_by,started_by_roles,limits,mode,driver)
 SELECT organization,id,id,pg_temp.id(70),'batch','v1',pg_temp.id(71),id,0,'batch',
 ARRAY[pg_temp.id(70)],'running','writer','{}','{}','explicit','manual' FROM agent_sessions;
INSERT INTO agent_feeds(organization,id,root_run_id)
 SELECT organization,id,id FROM agent_sessions;
COMMIT;
RESET ROLE;
RESET dream_agent.organization;
SET ROLE agent_runtime;
CREATE PROCEDURE pg_temp.commit_work(finishing boolean) LANGUAGE plpgsql AS $$
DECLARE
 starts agent_batch_start[] := '{}';
 finishes agent_batch_finish[] := '{}';
 started agent_steps[];
 finished agent_steps[];
BEGIN
 -- The existing helper offsets public and diagnostic event IDs by 500 and 600.
 -- Use distinct residue classes modulo three to avoid collisions across runs.
 IF finishing THEN
   SELECT array_agg(pg_temp.batch_finish('load',i,1,1,3*i,i)) INTO finishes FROM generate_series(1,:runs) i;
 ELSE
   SELECT array_agg(pg_temp.batch_start('load',i,1,3*i)) INTO starts FROM generate_series(1,:runs) i;
 END IF;
 CALL agent_commit_journal(starts,finishes,started,finished);
 PERFORM pg_temp.verify(cardinality(started)=cardinality(starts) AND
   cardinality(finished)=cardinality(finishes),'committed receipt count');
END
$$;

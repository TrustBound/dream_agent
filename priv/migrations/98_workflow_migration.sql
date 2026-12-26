--- migration:up
-- A trusted adapter resolves current authority and validates the full inventory
-- under the same locks and transaction. The immutable mapping and disposition
-- references identify that exact plan. Never accept these records from a client.
CREATE FUNCTION agent_apply_workflow_migration(
 worker uuid, claim bigint, plan agent_definition_transitions,
 links agent_definition_receipts[], reviews agent_definition_reviews[]
) RETURNS agent_runs LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
 current_run agent_runs;
 next_run agent_runs;
BEGIN
 current_run := agent_lock_worker(plan.organization,plan.run_id,worker,claim);
 IF current_run.status IS DISTINCT FROM 'waiting'
    OR current_run.run_version IS DISTINCT FROM plan.original_version
    OR plan.recorded_in IS DISTINCT FROM pg_current_xact_id()
    OR plan.valid IS NOT TRUE OR plan.resulting_version IS NULL
    OR links IS NULL OR reviews IS NULL
    OR NOT EXISTS (SELECT FROM agent_definition_pins p WHERE
      (p.organization,p.run_id,p.run_version,p.agent_ref,p.definition_version)=
      (current_run.organization,current_run.id,current_run.run_version,
       current_run.agent_ref,current_run.definition_version))
    OR EXISTS (SELECT FROM unnest(links) l WHERE
      (l.organization,l.run_id,l.transition_id) IS DISTINCT FROM
      (plan.organization,plan.run_id,plan.id))
    OR EXISTS (SELECT FROM unnest(reviews) r WHERE
      (r.organization,r.run_id,r.transition_id) IS DISTINCT FROM
      (plan.organization,plan.run_id,plan.id)) THEN
   RAISE EXCEPTION 'Workflow migration conflict' USING ERRCODE='55000';
 END IF;
 UPDATE agent_runs SET agent_ref=plan.target_agent_ref,
   definition_version=plan.target_definition_version,run_version=plan.resulting_version
 WHERE organization=plan.organization AND id=plan.run_id
   AND run_version=plan.original_version AND status='waiting'
 RETURNING * INTO STRICT next_run;
 INSERT INTO agent_definition_transitions SELECT
   plan.organization,plan.id,plan.run_id,plan.original_version,plan.target_agent_ref,
   plan.target_definition_version,plan.resulting_version,plan.actor,plan.authority_agent_ref,
   plan.agent_refs,plan.authority_ref,plan.mapping_ref,plan.valid,plan.validation_ref,
   pg_current_xact_id(),clock_timestamp();
 INSERT INTO agent_definition_receipts SELECT * FROM unnest(links);
 INSERT INTO agent_definition_reviews SELECT * FROM unnest(reviews);
 PERFORM agent_lock_worker(plan.organization,plan.run_id,worker,claim);
 RETURN next_run;
END
$body$;
UPDATE agent_schema_version SET version=98;
--- migration:down
DROP FUNCTION agent_apply_workflow_migration(uuid,bigint,agent_definition_transitions,
 agent_definition_receipts[],agent_definition_reviews[]);
UPDATE agent_schema_version SET version=97;
--- migration:end

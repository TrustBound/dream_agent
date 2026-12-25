--- migration:up
-- The harness supplies the reviewed and current binding under its authority
-- locks. The details reference covers destination, arguments, preconditions
-- and the exact tool contract. A matching receipt alone grants no authority.
CREATE TYPE agent_revision_policy AS ENUM ('fresh_review','resubmit');
CREATE TYPE agent_revision_route AS ENUM ('same_revision','fresh_review','resubmit');
CREATE FUNCTION agent_check_approval_revision(tenant text, decision_key uuid, approval_key uuid,
  effective agent_action_revisions, policy agent_revision_policy)
RETURNS agent_revision_route LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  prior record;
  approved agent_decisions;
BEGIN
  IF tenant IS DISTINCT FROM effective.organization OR policy IS NULL THEN
    RAISE EXCEPTION 'Expected scoped revision and policy' USING ERRCODE='55000';
  END IF;
  approved := agent_lock_decision(tenant,decision_key);
  SELECT (h.fact).effective_action_ref,(h.fact).effective_revision,h.effective_details INTO prior
    FROM agent_load_approval_history(tenant,decision_key) h
    WHERE (h.fact).id=approval_key AND (h.fact).action='closed'
      AND (h.fact).requested_outcome='approved' AND (h.fact).refusal IS NULL
      AND h.requested_details=h.effective_details
      AND (h.fact).requested_action_ref=(h.fact).effective_action_ref
      AND (h.fact).requested_revision=(h.fact).effective_revision;
  IF NOT FOUND OR approved.status IS DISTINCT FROM 'closed' OR approved.outcome IS DISTINCT FROM 'approved'
     OR (approved.action_ref,approved.revision) IS DISTINCT FROM (prior.effective_action_ref,prior.effective_revision)
     OR prior.effective_action_ref IS DISTINCT FROM effective.action_ref
     OR NOT EXISTS (SELECT FROM agent_action_revisions r WHERE r=effective)
     OR NOT agent_content_available(tenant,effective.details_ref) THEN
    RAISE EXCEPTION 'Approval or action unavailable' USING ERRCODE='55000';
  END IF;
  IF prior.effective_revision=effective.revision AND prior.effective_details=effective.details_ref THEN
    RETURN 'same_revision';
  END IF;
  RETURN policy::text::agent_revision_route;
END
$body$;
UPDATE agent_schema_version SET version=73;
--- migration:down
DROP FUNCTION agent_check_approval_revision(text,uuid,uuid,agent_action_revisions,agent_revision_policy);
DROP TYPE agent_revision_route,agent_revision_policy;
UPDATE agent_schema_version SET version=72;
--- migration:end

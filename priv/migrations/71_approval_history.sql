--- migration:up
-- Resolve historical bindings exclusively from the immutable records. A
-- reviewed version, the submitted revision and the effective decision can
-- differ. Never substitute a current decision for a missing snapshot.
CREATE FUNCTION agent_load_approval_history(tenant text, decision_key uuid)
RETURNS TABLE(fact agent_decision_records, requested_details uuid, effective_details uuid)
LANGUAGE sql STABLE SECURITY INVOKER AS $body$
  SELECT r, requested.details_ref, effective.details_ref
    FROM agent_decision_records r
    JOIN agent_decisions d ON (d.organization,d.id)=(r.organization,r.decision_id)
    LEFT JOIN agent_action_revisions effective ON r.action_snapshot_recorded AND
      (effective.organization,effective.action_ref,effective.revision)
       =(r.organization,r.effective_action_ref,r.effective_revision)
    LEFT JOIN agent_action_revisions requested ON r.action_snapshot_recorded AND
      (requested.organization,requested.action_ref,requested.revision)
       =(r.organization,r.requested_action_ref,r.requested_revision)
      AND EXISTS (SELECT FROM agent_decision_records prior
        WHERE (prior.organization,prior.decision_id)=(r.organization,r.decision_id)
        AND prior.position<=r.position AND prior.action_snapshot_recorded
        AND (prior.effective_version,prior.effective_action_ref,prior.effective_revision)
          =(r.reviewed_version,r.requested_action_ref,r.requested_revision))
    WHERE r.organization=tenant AND r.decision_id=decision_key AND d.kind='approval'
      AND tenant=NULLIF(current_setting('dream_agent.organization',true),'')
    ORDER BY r.position
$body$;
UPDATE agent_schema_version SET version=71;
--- migration:down
DROP FUNCTION agent_load_approval_history(text,uuid);
UPDATE agent_schema_version SET version=70;
--- migration:end

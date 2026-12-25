--- migration:up
-- A trusted driver holds the capacity reservation and permission evidence
-- through commit. A notification or an unlocked capacity count is not proof.
CREATE TYPE agent_work_admission AS (
  checked_in xid8, organization text, worker uuid, tree_id uuid, trigger_id uuid,
  target_id uuid, run_version uuid, observed_generation bigint,
  capacity_ref uuid, eligible boolean
);

-- Existing run targets only. Missing rows and skipped locks leave the
-- durable target unchanged. The caller releases unused capacity on a miss.
CREATE FUNCTION agent_claim_eligible_work(
  admission agent_work_admission, duration_microseconds numeric
) RETURNS agent_wakeups LANGUAGE plpgsql AS $body$
DECLARE
  tree agent_run_trees;
  work agent_wakeups;
  transfer boolean;
BEGIN
  IF admission.checked_in IS DISTINCT FROM pg_current_xact_id()
     OR admission.eligible IS NOT TRUE OR admission.capacity_ref IS NULL
     OR admission.worker IS NULL THEN
    RETURN NULL;
  END IF;
  PERFORM agent_require_admission(admission.worker);
  SELECT * INTO tree FROM agent_run_trees t
    WHERE t.organization=admission.organization AND t.root_run_id=admission.tree_id
      AND t.generation=admission.observed_generation FOR UPDATE SKIP LOCKED;
  IF NOT FOUND THEN RETURN NULL; END IF;
  transfer := tree.owner IS NULL OR tree.lease_until<=clock_timestamp();
  IF NOT transfer AND tree.owner<>admission.worker THEN RETURN NULL; END IF;
  PERFORM FROM agent_runs r WHERE r.organization=tree.organization AND r.root_run_id=tree.root_run_id
    AND r.id=admission.target_id AND r.run_version=admission.run_version
    AND r.status<>'finished' FOR UPDATE SKIP LOCKED;
  IF NOT FOUND THEN RETURN NULL; END IF;
  SELECT * INTO work FROM agent_wakeups w WHERE w.organization=tree.organization
    AND w.root_run_id=tree.root_run_id AND w.trigger_id=admission.trigger_id
    AND w.target_id=admission.target_id AND w.accepted_transaction IS DISTINCT FROM pg_current_xact_id()
    AND (w.disposition='ready' OR (w.disposition='claimed'
      AND (w.claimed_generation<tree.generation OR (transfer AND w.claimed_generation=tree.generation))))
    FOR UPDATE SKIP LOCKED;
  IF NOT FOUND THEN RETURN NULL; END IF;
  IF transfer THEN
    tree := agent_claim_tree(tree.organization,tree.root_run_id,admission.worker,duration_microseconds);
  END IF;
  UPDATE agent_wakeups w SET disposition='claimed',claimed_generation=tree.generation
    WHERE w.organization=work.organization AND w.trigger_id=work.trigger_id AND w.target_id=work.target_id
    RETURNING * INTO STRICT work;
  PERFORM agent_lock_worker(tree.organization,work.target_id,admission.worker,tree.generation);
  RETURN work;
END
$body$;

UPDATE agent_schema_version SET version = 50;

--- migration:down
DROP FUNCTION agent_claim_eligible_work(agent_work_admission,numeric);
DROP TYPE agent_work_admission;
UPDATE agent_schema_version SET version = 49;

--- migration:end

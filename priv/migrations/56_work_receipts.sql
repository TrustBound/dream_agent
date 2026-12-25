--- migration:up
-- A reservation identifies a capacity grant, not a trigger or an ownership
-- generation. Keep the transaction identity so a lost reply can be matched
-- even after a subsequent generation claims the same work.
CREATE TABLE agent_work_receipts (
  organization text NOT NULL,
  trigger_id uuid NOT NULL,
  target_id uuid NOT NULL,
  root_run_id uuid NOT NULL,
  run_version uuid NOT NULL,
  worker uuid NOT NULL,
  capacity_ref uuid NOT NULL,
  checked_in xid8 NOT NULL,
  observed_generation bigint NOT NULL,
  claimed_generation bigint NOT NULL,
  PRIMARY KEY (organization,trigger_id,target_id,claimed_generation),
  FOREIGN KEY (organization,trigger_id,target_id) REFERENCES agent_wakeups,
  FOREIGN KEY (organization,target_id,root_run_id) REFERENCES agent_runs(organization,id,root_run_id)
);
CREATE INDEX agent_work_reservation ON agent_work_receipts
  (organization,worker,capacity_ref,checked_in);
ALTER TABLE agent_work_receipts ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_work_receipts FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_work_receipts
  USING (organization=NULLIF(current_setting('dream_agent.organization',true),'')
    OR (current_user='agent_runtime' AND current_setting('dream_agent.scope',true)='runtime'));
CREATE TRIGGER agent_preserve_work_receipt
  BEFORE UPDATE OR DELETE OR TRUNCATE ON agent_work_receipts
  FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();

CREATE OR REPLACE FUNCTION agent_claim_eligible_work(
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
  INSERT INTO agent_work_receipts(organization,trigger_id,target_id,root_run_id,run_version,
      worker,capacity_ref,checked_in,observed_generation,claimed_generation)
    VALUES(work.organization,work.trigger_id,work.target_id,work.root_run_id,admission.run_version,
      admission.worker,admission.capacity_ref,admission.checked_in,admission.observed_generation,
      work.claimed_generation);
  PERFORM agent_lock_worker(tree.organization,work.target_id,admission.worker,tree.generation);
  RETURN work;
END
$body$;

UPDATE agent_schema_version SET version = 56;

--- migration:down
CREATE OR REPLACE FUNCTION agent_claim_eligible_work(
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

DROP TABLE agent_work_receipts;
UPDATE agent_schema_version SET version = 55;

--- migration:end

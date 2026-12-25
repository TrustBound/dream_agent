--- migration:up
-- Existing wake-ups predate this transaction. Stamp new inserts in the
-- database so an uncommitted trigger cannot reactivate a parked tree.
ALTER TABLE agent_wakeups ADD COLUMN accepted_transaction xid8;
CREATE FUNCTION agent_stamp_wakeup() RETURNS trigger LANGUAGE plpgsql AS $body$
BEGIN
  NEW.accepted_transaction := pg_current_xact_id();
  RETURN NEW;
END
$body$;
CREATE TRIGGER agent_stamp_acceptance BEFORE INSERT ON agent_wakeups
  FOR EACH ROW EXECUTE FUNCTION agent_stamp_wakeup();
CREATE TRIGGER agent_preserve_acceptance BEFORE UPDATE OF accepted_transaction ON agent_wakeups
  FOR EACH ROW WHEN (OLD.accepted_transaction IS DISTINCT FROM NEW.accepted_transaction)
  EXECUTE FUNCTION agent_preserve_fact();

-- The driver has flushed the run and determined it can park. A warm
-- process has no exit yet, even while its run has waiting status.
CREATE FUNCTION agent_park_process(
  tenant text, member uuid, worker uuid, claim bigint, version_key uuid, instance uuid
) RETURNS boolean LANGUAGE plpgsql AS $body$
DECLARE
  selected agent_runs;
  observed timestamptz;
BEGIN
  selected := agent_lock_worker(tenant,member,worker,claim);
  IF selected.status <> 'waiting' OR selected.run_version IS DISTINCT FROM version_key
     OR NOT EXISTS (SELECT FROM agent_process_starts p WHERE
       (p.organization,p.run_id,p.process_id,p.owner_id,p.generation)=(tenant,member,instance,worker,claim)) THEN
    RAISE EXCEPTION 'No current waiting process' USING ERRCODE='55000';
  END IF;
  PERFORM agent_record_process_exit(tenant,member,worker,claim,version_key,instance,'parked');
  -- Write the shared row even when retaining the lease. Two final parkers
  -- cannot both rely on an earlier snapshot of the other process.
  UPDATE agent_run_trees SET generation=claim
    WHERE organization=tenant AND root_run_id=selected.root_run_id;
  IF EXISTS(SELECT FROM agent_runs r WHERE r.organization=tenant AND r.root_run_id=selected.root_run_id
      AND ((r.driver='automatic' AND r.status IN ('running','ready')) OR EXISTS(
        SELECT FROM agent_process_starts p WHERE p.organization=r.organization AND p.run_id=r.id
          AND p.owner_id=worker AND p.generation=claim AND NOT EXISTS(
            SELECT FROM agent_process_exits e WHERE e.organization=p.organization
              AND e.run_id=p.run_id AND e.process_id=p.process_id)))) THEN
    PERFORM agent_lock_worker(tenant,member,worker,claim);
    RETURN false;
  END IF;
  UPDATE agent_wakeups SET disposition='ready',claimed_generation=NULL
    WHERE organization=tenant AND root_run_id=selected.root_run_id
      AND disposition='claimed' AND claimed_generation=claim;
  observed := clock_timestamp();
  PERFORM agent_lock_worker(tenant,member,worker,claim);
  INSERT INTO agent_tree_releases(organization,root_run_id,owner_id,generation,released_at)
    VALUES(tenant,selected.root_run_id,worker,claim,observed);
  UPDATE agent_run_trees SET owner=NULL,lease_until=NULL
    WHERE organization=tenant AND root_run_id=selected.root_run_id AND lease_until>clock_timestamp();
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Ownership expired during park' USING ERRCODE='55000';
  END IF;
  RETURN true;
END
$body$;

-- The driver checks current permission, capacity, session order and the
-- specific wait under lock in this transaction. Manual work stays manual.
CREATE FUNCTION agent_claim_parked_work(
  tenant text, tree_id uuid, worker uuid, duration_microseconds numeric,
  trigger_key uuid, target uuid, version_key uuid
) RETURNS agent_wakeups LANGUAGE plpgsql AS $body$
DECLARE
  tree agent_run_trees;
  work agent_wakeups;
BEGIN
  PERFORM agent_require_admission(worker);
  PERFORM FROM agent_run_trees WHERE organization=tenant AND root_run_id=tree_id AND owner IS NULL FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Tree not parked' USING ERRCODE='55000';
  END IF;
  PERFORM FROM agent_runs WHERE organization=tenant AND root_run_id=tree_id AND id=target
    AND run_version=version_key AND driver='automatic' AND status='waiting' FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Waiting target unavailable' USING ERRCODE='55000';
  END IF;
  PERFORM FROM agent_wakeups WHERE organization=tenant AND root_run_id=tree_id
    AND trigger_id=trigger_key AND target_id=target AND disposition='ready'
    AND accepted_transaction IS DISTINCT FROM pg_current_xact_id() FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Committed wake-up unavailable' USING ERRCODE='55000';
  END IF;
  tree := agent_claim_tree(tenant,tree_id,worker,duration_microseconds);
  work := agent_claim_wakeup(tenant,tree_id,worker,tree.generation,trigger_key,target);
  IF work.trigger_id IS NULL THEN
    RAISE EXCEPTION 'Lost wake-up' USING ERRCODE='55000';
  END IF;
  RETURN work;
END
$body$;

UPDATE agent_schema_version SET version = 49;

--- migration:down
DROP FUNCTION agent_claim_parked_work(text,uuid,uuid,numeric,uuid,uuid,uuid);
DROP FUNCTION agent_park_process(text,uuid,uuid,bigint,uuid,uuid);
DROP TRIGGER agent_preserve_acceptance ON agent_wakeups;
DROP TRIGGER agent_stamp_acceptance ON agent_wakeups;
DROP FUNCTION agent_stamp_wakeup();
ALTER TABLE agent_wakeups DROP COLUMN accepted_transaction;
UPDATE agent_schema_version SET version = 48;

--- migration:end

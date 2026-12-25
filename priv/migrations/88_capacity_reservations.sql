--- migration:up
-- The trusted allocator supplies an eligible slot from its own pool. A slot
-- can serve multiple organizations but cannot have two live reservations.
CREATE TABLE agent_capacity_reservations (
  organization text NOT NULL,
  capacity_ref uuid PRIMARY KEY,
  slot_ref uuid NOT NULL,
  worker uuid NOT NULL,
  trigger_id uuid NOT NULL,
  target_id uuid NOT NULL,
  claimed_in xid8,
  released_in xid8,
  FOREIGN KEY (organization,trigger_id,target_id) REFERENCES agent_wakeups
);
CREATE UNIQUE INDEX agent_one_live_reservation ON agent_capacity_reservations(slot_ref)
  WHERE released_in IS NULL;
ALTER TABLE agent_capacity_reservations ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_capacity_reservations FORCE ROW LEVEL SECURITY;
CREATE POLICY runtime_only ON agent_capacity_reservations
  USING (current_user='agent_runtime' AND current_setting('dream_agent.scope',true)='runtime');
CREATE TRIGGER agent_preserve_capacity_history BEFORE DELETE OR TRUNCATE ON agent_capacity_reservations
  FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();
CREATE TRIGGER agent_preserve_capacity_binding BEFORE UPDATE ON agent_capacity_reservations
  FOR EACH ROW WHEN (OLD.released_in IS NOT NULL
    OR (OLD.organization,OLD.capacity_ref,OLD.slot_ref,OLD.worker,OLD.trigger_id,OLD.target_id)
       IS DISTINCT FROM (NEW.organization,NEW.capacity_ref,NEW.slot_ref,NEW.worker,NEW.trigger_id,NEW.target_id)
    OR (OLD.claimed_in IS NOT NULL AND OLD.claimed_in IS DISTINCT FROM NEW.claimed_in))
  EXECUTE FUNCTION agent_preserve_fact();

CREATE FUNCTION agent_reserve_slot(
  tenant text, server_id uuid, slot_key uuid, reservation uuid, trigger_key uuid, target_key uuid
) RETURNS boolean LANGUAGE plpgsql SECURITY INVOKER AS $body$
BEGIN
  PERFORM agent_require_admission(server_id);
  INSERT INTO agent_capacity_reservations(organization,worker,slot_ref,capacity_ref,trigger_id,target_id)
    VALUES(tenant,server_id,slot_key,reservation,trigger_key,target_key)
    ON CONFLICT (slot_ref) WHERE released_in IS NULL DO NOTHING;
  RETURN FOUND;
END
$body$;

CREATE FUNCTION agent_claim_reserved_work(
  admission agent_work_admission, duration_microseconds numeric
) RETURNS agent_wakeups LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  work agent_wakeups;
BEGIN
  PERFORM FROM agent_capacity_reservations r
    WHERE (r.organization,r.worker,r.capacity_ref,r.trigger_id,r.target_id)=
      (admission.organization,admission.worker,admission.capacity_ref,admission.trigger_id,admission.target_id)
      AND r.claimed_in IS NULL AND r.released_in IS NULL FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'No matching unused capacity reservation' USING ERRCODE='55000';
  END IF;
  work := agent_claim_eligible_work(admission,duration_microseconds);
  IF work.trigger_id IS NOT NULL THEN
    UPDATE agent_capacity_reservations SET claimed_in=pg_current_xact_id()
      WHERE capacity_ref=admission.capacity_ref;
  END IF;
  RETURN work;
END
$body$;

CREATE FUNCTION agent_lock_reserved_work(original agent_work_admission, fresh agent_work_admission)
RETURNS agent_runs LANGUAGE plpgsql SECURITY INVOKER AS $body$
BEGIN
  PERFORM FROM agent_capacity_reservations r
    WHERE (r.organization,r.worker,r.capacity_ref,r.trigger_id,r.target_id,r.claimed_in)=
      (original.organization,original.worker,original.capacity_ref,original.trigger_id,
       original.target_id,original.checked_in)
      AND r.released_in IS NULL FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'The original reservation is not active' USING ERRCODE='55000';
  END IF;
  RETURN agent_lock_claimed_work(original,fresh);
END
$body$;

CREATE FUNCTION agent_release_slot(tenant text, server_id uuid, reservation uuid)
RETURNS boolean LANGUAGE plpgsql SECURITY INVOKER AS $body$
BEGIN
  UPDATE agent_capacity_reservations SET released_in=pg_current_xact_id()
    WHERE organization=tenant AND worker=server_id AND capacity_ref=reservation
      AND released_in IS NULL;
  RETURN FOUND;
END
$body$;
UPDATE agent_schema_version SET version = 88;

--- migration:down
DROP FUNCTION agent_release_slot(text,uuid,uuid);
DROP FUNCTION agent_lock_reserved_work(agent_work_admission,agent_work_admission);
DROP FUNCTION agent_claim_reserved_work(agent_work_admission,numeric);
DROP FUNCTION agent_reserve_slot(text,uuid,uuid,uuid,uuid,uuid);
DROP TABLE agent_capacity_reservations;
UPDATE agent_schema_version SET version = 87;

--- migration:end

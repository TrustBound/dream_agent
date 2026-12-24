--- migration:up
-- The worker UUID names one server instance across all of its trees. Only
-- the runtime role sees this coordination row. The trusted operator adapter
-- records its authorization decision before closing intake.
CREATE TABLE agent_runtime_admissions (
  owner_id uuid PRIMARY KEY,
  drain_authority uuid,
  requested_at timestamptz,
  CHECK ((drain_authority IS NULL)=(requested_at IS NULL))
);
ALTER TABLE agent_runtime_admissions ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_runtime_admissions FORCE ROW LEVEL SECURITY;
CREATE POLICY runtime_only ON agent_runtime_admissions
  USING (current_user='agent_runtime' AND current_setting('dream_agent.scope',true)='runtime');

CREATE TABLE agent_tree_releases (
  organization text NOT NULL,
  root_run_id uuid NOT NULL,
  generation bigint NOT NULL,
  owner_id uuid NOT NULL REFERENCES agent_runtime_admissions,
  released_at timestamptz NOT NULL,
  PRIMARY KEY(organization,root_run_id,generation),
  FOREIGN KEY (organization,root_run_id) REFERENCES agent_run_trees
);
ALTER TABLE agent_tree_releases ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_tree_releases FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_tree_releases
  USING (organization = NULLIF(current_setting('dream_agent.organization',true),'')
    OR (current_user='agent_runtime' AND current_setting('dream_agent.scope',true)='runtime'));
CREATE TRIGGER agent_preserve_release BEFORE UPDATE OR DELETE OR TRUNCATE
  ON agent_tree_releases FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();

-- Take this shared lock in the same transaction as every new runtime
-- admission. Parallel admissions can proceed. Beginning a drain orders
-- itself after all accepted work and prevents a late claim from slipping in.
CREATE FUNCTION agent_require_admission(worker uuid)
RETURNS void LANGUAGE plpgsql SECURITY INVOKER AS $body$
BEGIN
  INSERT INTO agent_runtime_admissions(owner_id) VALUES(worker)
    ON CONFLICT(owner_id) DO NOTHING;
  PERFORM FROM agent_runtime_admissions
    WHERE owner_id=worker AND drain_authority IS NULL FOR SHARE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Runtime no longer accepting work' USING ERRCODE='object_not_in_prerequisite_state';
  END IF;
END
$body$;

CREATE FUNCTION agent_begin_drain(worker uuid, authority_ref uuid)
RETURNS agent_runtime_admissions LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  receipt agent_runtime_admissions;
BEGIN
  IF authority_ref IS NULL THEN
    RAISE EXCEPTION 'Missing drain authorization record' USING ERRCODE='insufficient_privilege';
  END IF;
  INSERT INTO agent_runtime_admissions AS a(owner_id,drain_authority,requested_at)
    VALUES(worker,authority_ref,clock_timestamp())
    ON CONFLICT(owner_id) DO UPDATE SET
      drain_authority=coalesce(a.drain_authority,excluded.drain_authority),
      requested_at=coalesce(a.requested_at,clock_timestamp())
    RETURNING * INTO STRICT receipt;
  RETURN receipt;
END
$body$;

-- Keep the first receipt even on reconnect. A replacement server uses
-- its own owner ID and never reopens the draining instance.
CREATE TRIGGER agent_preserve_drain BEFORE UPDATE ON agent_runtime_admissions
  FOR EACH ROW WHEN (OLD.owner_id IS DISTINCT FROM NEW.owner_id OR
    (OLD.drain_authority IS NOT NULL AND OLD IS DISTINCT FROM NEW))
  EXECUTE FUNCTION agent_preserve_fact();
CREATE TRIGGER agent_keep_admission BEFORE DELETE OR TRUNCATE ON agent_runtime_admissions
  FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();

-- A renewal keeps its generation. A new owner or a new generation must
-- pass admission even when a server is reclaiming its former tree.
CREATE FUNCTION agent_check_owner_admission() RETURNS trigger
LANGUAGE plpgsql SECURITY INVOKER AS $body$
BEGIN
  IF NEW.owner IS NOT NULL AND (TG_OP='INSERT'
     OR (NEW.owner,NEW.generation) IS DISTINCT FROM (OLD.owner,OLD.generation)) THEN
    PERFORM agent_require_admission(NEW.owner);
  END IF;
  RETURN NEW;
END
$body$;
CREATE TRIGGER agent_runtime_accepts_owner
BEFORE INSERT OR UPDATE OF owner,generation ON agent_run_trees FOR EACH ROW
  WHEN (current_user='agent_runtime') EXECUTE FUNCTION agent_check_owner_admission();

CREATE FUNCTION agent_check_process_admission() RETURNS trigger
LANGUAGE plpgsql SECURITY INVOKER AS $body$
BEGIN
  PERFORM agent_require_admission(NEW.owner_id);
  RETURN NEW;
END
$body$;
CREATE TRIGGER agent_runtime_accepts_process
BEFORE INSERT ON agent_process_starts FOR EACH ROW
  WHEN (current_user='agent_runtime') EXECUTE FUNCTION agent_check_process_admission();

-- A runtime adapter may take a wake-up or add a child directly while
-- finishing another transaction. Enforce intake on those paths as well.
-- An unowned tree awaiting a server has no local intake to check here.
CREATE FUNCTION agent_check_tree_admission() RETURNS trigger
LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  tree agent_run_trees;
BEGIN
  SELECT * INTO tree FROM agent_run_trees WHERE (organization,root_run_id)=
    (NEW.organization,NEW.root_run_id) FOR SHARE;
  IF TG_TABLE_NAME='agent_wakeups' THEN
    IF tree.owner IS NULL OR NEW.claimed_generation IS DISTINCT FROM tree.generation THEN
      RAISE EXCEPTION 'Missing current claim' USING ERRCODE='object_not_in_prerequisite_state';
    END IF;
  END IF;
  IF tree.owner IS NOT NULL THEN
    PERFORM agent_require_admission(tree.owner);
    IF tree.lease_until<=clock_timestamp() THEN
      RAISE EXCEPTION 'Admission expired' USING ERRCODE='object_not_in_prerequisite_state';
    END IF;
  END IF;
  RETURN NEW;
END
$body$;
CREATE TRIGGER agent_runtime_accepts_claim
BEFORE INSERT OR UPDATE OF disposition,claimed_generation ON agent_wakeups FOR EACH ROW
  WHEN (current_user='agent_runtime' AND NEW.disposition='claimed') EXECUTE FUNCTION agent_check_tree_admission();
CREATE TRIGGER agent_runtime_accepts_run
BEFORE INSERT ON agent_runs FOR EACH ROW
  WHEN (current_user='agent_runtime') EXECUTE FUNCTION agent_check_tree_admission();

-- A queue candidate is a hint. The driver checks session eligibility,
-- capacity and authorization before this conditional write in the same
-- transaction. Acquire the admission lock before the tree and queue rows.
CREATE FUNCTION agent_claim_wakeup(
  tenant text, tree_id uuid, worker uuid, claim bigint, trigger_key uuid, target uuid
) RETURNS agent_wakeups LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  work agent_wakeups;
  tree agent_run_trees;
BEGIN
  PERFORM agent_require_admission(worker);
  SELECT * INTO tree FROM agent_run_trees
    WHERE (organization,root_run_id,owner,generation)=(tenant,tree_id,worker,claim)
    FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'No current tree ownership' USING ERRCODE='object_not_in_prerequisite_state';
  END IF;
  PERFORM FROM agent_wakeups WHERE (organization,root_run_id,trigger_id,target_id)=
    (tenant,tree_id,trigger_key,target) FOR UPDATE;
  IF tree.lease_until<=clock_timestamp() THEN
    RAISE EXCEPTION 'Work claim expired' USING ERRCODE='object_not_in_prerequisite_state';
  END IF;
  UPDATE agent_wakeups SET disposition='claimed',claimed_generation=claim
    WHERE (organization,root_run_id,trigger_id,target_id)=(tenant,tree_id,trigger_key,target)
      AND disposition='ready' RETURNING * INTO work;
  RETURN work;
END
$body$;

-- Release after the relevant process endings and final journal flush.
-- A parked lead may still have live descendants. Do not infer their
-- completion from the lead status, or mistake a crash for a clean drain.
CREATE FUNCTION agent_release_tree(
  tenant text, tree_id uuid, worker uuid, claim bigint, remaining agent_work_target[]
) RETURNS agent_tree_releases LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  tree agent_run_trees;
  receipt agent_tree_releases;
  work agent_work_target;
  observed timestamptz;
BEGIN
  PERFORM FROM agent_runtime_admissions WHERE owner_id=worker AND drain_authority IS NOT NULL FOR SHARE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Runtime is not draining' USING ERRCODE='object_not_in_prerequisite_state';
  END IF;
  SELECT * INTO tree FROM agent_run_trees
    WHERE (organization,root_run_id)=(tenant,tree_id) FOR UPDATE;
  IF NOT FOUND OR (tree.owner,tree.generation) IS DISTINCT FROM (worker,claim)
     OR tree.lease_until<=clock_timestamp() THEN
    RAISE EXCEPTION 'No current tree ownership' USING ERRCODE='object_not_in_prerequisite_state';
  END IF;
  IF EXISTS(SELECT FROM agent_runs r JOIN agent_process_starts p
      ON (p.organization,p.run_id)=(r.organization,r.id)
    WHERE (r.organization,r.root_run_id,p.owner_id,p.generation)=(tenant,tree_id,worker,claim)
      AND NOT EXISTS(SELECT FROM agent_process_exits e
        WHERE (e.organization,e.run_id,e.process_id)=(p.organization,p.run_id,p.process_id))) THEN
    RAISE EXCEPTION 'A tree member is still active' USING ERRCODE='object_not_in_prerequisite_state';
  END IF;
  IF remaining IS NULL THEN
    RAISE EXCEPTION 'Missing runnable work' USING ERRCODE='invalid_parameter_value';
  END IF;
  UPDATE agent_wakeups SET disposition='ready',claimed_generation=NULL
    WHERE (organization,root_run_id,disposition,claimed_generation)=(tenant,tree_id,'claimed',claim);
  FOREACH work IN ARRAY remaining LOOP
    IF NOT EXISTS(SELECT FROM agent_runs r
        WHERE (r.organization,r.root_run_id,r.id)=(tenant,tree_id,work.target_id)
          AND r.driver='automatic' AND r.status IN ('running','ready')) THEN
      RAISE EXCEPTION 'Work target unavailable' USING ERRCODE='object_not_in_prerequisite_state';
    END IF;
    PERFORM agent_enqueue_wakeup(tenant,work,tree_id,clock_timestamp());
  END LOOP;
  IF EXISTS(SELECT FROM agent_runs r
      WHERE (r.organization,r.root_run_id)=(tenant,tree_id)
        AND r.driver='automatic' AND r.status IN ('running','ready')
        AND NOT EXISTS(SELECT FROM agent_wakeups w
          WHERE (w.organization,w.root_run_id,w.target_id)=(r.organization,r.root_run_id,r.id)
            AND w.disposition='ready')) THEN
    RAISE EXCEPTION 'Missing runnable member' USING ERRCODE='object_not_in_prerequisite_state';
  END IF;
  observed := clock_timestamp();
  IF tree.lease_until<=observed THEN
    RAISE EXCEPTION 'Ownership expired before release' USING ERRCODE='object_not_in_prerequisite_state';
  END IF;
  INSERT INTO agent_tree_releases(organization,root_run_id,owner_id,generation,released_at)
    VALUES(tenant,tree_id,worker,claim,observed) RETURNING * INTO STRICT receipt;
  UPDATE agent_run_trees SET owner=NULL,lease_until=NULL
    WHERE organization=tenant AND root_run_id=tree_id;
  RETURN receipt;
END
$body$;

UPDATE agent_schema_version SET version=37;

--- migration:down
DROP FUNCTION agent_release_tree(text,uuid,uuid,bigint,agent_work_target[]);
DROP FUNCTION agent_claim_wakeup(text,uuid,uuid,bigint,uuid,uuid);
DROP TRIGGER agent_runtime_accepts_run ON agent_runs;
DROP TRIGGER agent_runtime_accepts_claim ON agent_wakeups;
DROP FUNCTION agent_check_tree_admission();
DROP TRIGGER agent_runtime_accepts_process ON agent_process_starts;
DROP FUNCTION agent_check_process_admission();
DROP TRIGGER agent_runtime_accepts_owner ON agent_run_trees;
DROP FUNCTION agent_check_owner_admission();
DROP FUNCTION agent_begin_drain(uuid,uuid);
DROP FUNCTION agent_require_admission(uuid);
DROP TABLE agent_tree_releases,agent_runtime_admissions;
UPDATE agent_schema_version SET version=36;

--- migration:end

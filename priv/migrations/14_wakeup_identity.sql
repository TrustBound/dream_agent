--- migration:up
-- Reuse the journal's work target and composite primary key. The caller
-- writes the originating fact and all of its targets in the same transaction.
CREATE FUNCTION agent_enqueue_wakeup(
  tenant text, work agent_work_target, tree uuid, accepted timestamptz
) RETURNS agent_wakeups LANGUAGE sql VOLATILE SECURITY INVOKER AS $body$
  INSERT INTO agent_wakeups
    (organization,trigger_id,target_id,root_run_id,cause,disposition,accepted_at)
    VALUES (tenant,(work).trigger_id,(work).target_id,tree,(work).cause,'ready',accepted)
    RETURNING *;
$body$;

-- The target may precede its run. It can acquire a tree, never switch
-- trees. Later workers can record a claim and its disposition independently.
CREATE TRIGGER agent_keep_wakeup_identity
BEFORE UPDATE ON agent_wakeups FOR EACH ROW
WHEN (
  (OLD.organization,OLD.trigger_id,OLD.target_id,OLD.cause,OLD.accepted_at)
    IS DISTINCT FROM
  (NEW.organization,NEW.trigger_id,NEW.target_id,NEW.cause,NEW.accepted_at)
  OR (OLD.root_run_id IS NOT NULL AND OLD.root_run_id IS DISTINCT FROM NEW.root_run_id)
)
EXECUTE FUNCTION agent_preserve_fact();

CREATE TRIGGER agent_preserve_wakeups
BEFORE DELETE OR TRUNCATE ON agent_wakeups
FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();

UPDATE agent_schema_version SET version = 14;

--- migration:down
DROP TRIGGER agent_preserve_wakeups ON agent_wakeups;
DROP TRIGGER agent_keep_wakeup_identity ON agent_wakeups;
DROP FUNCTION agent_enqueue_wakeup(text,agent_work_target,uuid,timestamptz);
UPDATE agent_schema_version SET version = 13;

--- migration:end

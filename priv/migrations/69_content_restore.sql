--- migration:up
-- The restore adapter holds the database offline until every organization's
-- trusted removal ledger and independent journal have been reconciled.
CREATE FUNCTION agent_restore_removal(marker agent_content_removals)
RETURNS void LANGUAGE plpgsql SECURITY INVOKER AS $body$
BEGIN
  IF marker.organization IS DISTINCT FROM NULLIF(current_setting('dream_agent.organization',true),'')
     OR marker.removed_at IS NULL THEN
    RAISE EXCEPTION 'Invalid removal evidence' USING ERRCODE='55000';
  END IF;
  -- A removal can postdate the snapshot's last known identity.
  INSERT INTO agent_content_records VALUES(marker.organization,marker.reference)
    ON CONFLICT DO NOTHING;
  PERFORM FROM agent_content_records WHERE organization=marker.organization
    AND reference=marker.reference FOR UPDATE;
  DELETE FROM agent_content_bodies WHERE organization=marker.organization
    AND reference=marker.reference;
  INSERT INTO agent_content_removals SELECT marker.* ON CONFLICT DO NOTHING;
END
$body$;

-- Deduplicate visited references even when an old source graph contains cycles.
CREATE FUNCTION agent_content_available(tenant text, item uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY INVOKER AS $body$
  WITH RECURSIVE inputs(ref) AS (
    SELECT item
    UNION
    SELECT s.source_ref FROM inputs i JOIN agent_content_sources s
      ON s.organization=tenant AND s.derived_ref=i.ref
  )
  SELECT NOT EXISTS(SELECT FROM inputs i WHERE NOT EXISTS(
    SELECT FROM agent_content_bodies b WHERE b.organization=tenant AND b.reference=i.ref))
$body$;

-- Compare with the independent, ordered journal before discarding a derived
-- checkpoint. Never reconstruct effects from private bytes.
CREATE FUNCTION agent_check_restored_history(tenant text, target uuid, expected agent_steps[])
RETURNS void LANGUAGE plpgsql SECURITY INVOKER AS $body$
BEGIN
  PERFORM FROM agent_runs WHERE organization=tenant AND id=target FOR UPDATE;
  IF NOT FOUND OR expected IS DISTINCT FROM ARRAY(
    SELECT s FROM agent_steps s WHERE s.organization=tenant AND s.run_id=target
      ORDER BY s.sequence FOR UPDATE
  ) THEN
    RAISE EXCEPTION 'Incomplete restored history' USING ERRCODE='55000';
  END IF;
END
$body$;

CREATE FUNCTION agent_prune_checkpoint(tenant text, target uuid, checkpoint uuid, expected agent_steps[])
RETURNS void LANGUAGE plpgsql SECURITY INVOKER AS $body$
BEGIN
  PERFORM agent_check_restored_history(tenant,target,expected);
  IF NOT EXISTS (SELECT FROM agent_content_sources WHERE organization=tenant AND derived_ref=checkpoint)
     OR EXISTS (SELECT FROM agent_steps WHERE organization=tenant AND checkpoint IN(payload_ref,result_ref))
     OR EXISTS (SELECT FROM agent_content_sources s WHERE s.organization=tenant AND s.derived_ref=checkpoint
        AND NOT EXISTS (SELECT FROM agent_steps j WHERE j.organization=tenant AND j.run_id=target
          AND s.source_ref IN(j.payload_ref,j.result_ref))) THEN
    RAISE EXCEPTION 'Unverified checkpoint sources' USING ERRCODE='55000';
  END IF;
  DELETE FROM agent_content_bodies WHERE organization=tenant AND reference=checkpoint;
END
$body$;
UPDATE agent_schema_version SET version=69;
--- migration:down
DROP FUNCTION agent_prune_checkpoint(text,uuid,uuid,agent_steps[]);
DROP FUNCTION agent_check_restored_history(text,uuid,agent_steps[]);
DROP FUNCTION agent_content_available(text,uuid);
DROP FUNCTION agent_restore_removal(agent_content_removals);
UPDATE agent_schema_version SET version=68;
--- migration:end

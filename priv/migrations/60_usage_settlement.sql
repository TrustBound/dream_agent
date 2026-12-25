--- migration:up
-- Verify the provider evidence and current permission in the trusted
-- adapter. This accounting transaction never advances a step or run.
CREATE FUNCTION agent_settle_charge(
  tenant text, member uuid, worker uuid, claim bigint, charge agent_charge
) RETURNS agent_usage LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  tree agent_run_trees;
  attempt agent_billable_attempts;
  receipt agent_usage;
  basis agent_exposure;
  actual bigint;
  charged_at timestamptz;
BEGIN
  PERFORM agent_check_scope_role();
  IF tenant IS NULL OR tenant IS DISTINCT FROM NULLIF(current_setting('dream_agent.organization',true),'') THEN
    RAISE EXCEPTION 'Missing settlement scope' USING ERRCODE='42501';
  END IF;

  -- A finished run can still incur a charge. Fence its owner without
  -- granting the right to execute or reopening the cancelled run.
  SELECT t.* INTO tree FROM agent_run_trees t JOIN agent_runs r USING(organization,root_run_id)
    WHERE r.organization=tenant AND r.id=member FOR UPDATE OF t;
  IF NOT FOUND OR worker IS NULL OR tree.owner IS DISTINCT FROM worker
      OR tree.generation IS DISTINCT FROM claim OR tree.lease_until IS NULL
      OR tree.lease_until<=clock_timestamp() THEN
    RAISE EXCEPTION 'Stale settlement claim' USING ERRCODE='55000';
  END IF;
  SELECT * INTO attempt FROM agent_billable_attempts
    WHERE organization=tenant AND run_id=member AND attempt_id=charge.attempt_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Missing scoped attempt' USING ERRCODE='23503';
  END IF;
  IF least(charge.input_tokens,charge.output_tokens,charge.cache_write_tokens,
      charge.cache_read_tokens,charge.requests,charge.tool_uses,
      charge.cost_microdollars,charge.converted_amount)<0 THEN
    RAISE EXCEPTION 'Invalid usage' USING ERRCODE='23514';
  END IF;
  SELECT * INTO receipt FROM agent_usage
    WHERE organization=tenant AND attempt_id=attempt.attempt_id;
  IF FOUND THEN
    -- Local receipt IDs and timestamps are not provider evidence.
    charge.id := receipt.id;
    IF ROW(receipt.id,receipt.attempt_id,receipt.provider_message_id,
        receipt.input_tokens,receipt.output_tokens,receipt.cache_write_tokens,
        receipt.cache_read_tokens,receipt.requests,receipt.tool_uses,
        receipt.cost_microdollars,receipt.price_version,receipt.converted_amount,
        receipt.conversion_unit,receipt.conversion_version)::agent_charge
       IS DISTINCT FROM charge THEN
      RAISE EXCEPTION 'Conflicting usage evidence' USING ERRCODE='23514';
    END IF;
  END IF;

  charged_at := coalesce(receipt.at,clock_timestamp());
  FOR basis IN SELECT * FROM agent_exposure WHERE organization=tenant
      AND attempt_id=attempt.attempt_id ORDER BY budget_id FOR UPDATE LOOP
    actual := CASE WHEN basis.cap_unit='microdollars' THEN charge.cost_microdollars
      WHEN basis.cap_unit=charge.conversion_unit AND basis.conversion_version=charge.conversion_version
        THEN charge.converted_amount END;
    IF actual IS NULL OR basis.price_version IS DISTINCT FROM charge.price_version THEN
      RAISE EXCEPTION 'Incomplete or mismatched price evidence' USING ERRCODE='23514';
    END IF;
    IF basis.settled_at IS NULL THEN
      -- Serialize with shared admissions, including fixed-snapshot writers.
      UPDATE agent_budgets SET amount=amount WHERE organization=tenant AND id=basis.budget_id;
      IF NOT FOUND THEN
        RAISE EXCEPTION 'Missing scoped budget' USING ERRCODE='23503';
      END IF;
      UPDATE agent_exposure SET outstanding_amount=0,settled_at=charged_at
        WHERE organization=tenant AND budget_id=basis.budget_id AND attempt_id=attempt.attempt_id;
    END IF;
  END LOOP;
  IF receipt.id IS NULL THEN
    INSERT INTO agent_usage(id,organization,run_id,root_run_id,session_id,sequence,
      provider,model,attempt_id,provider_message_id,input_tokens,output_tokens,
      cache_write_tokens,cache_read_tokens,requests,tool_uses,cost_microdollars,
      price_version,converted_amount,conversion_unit,conversion_version,at)
    VALUES(charge.id,tenant,member,tree.root_run_id,attempt.session_id,attempt.sequence,
      attempt.provider,attempt.model,attempt.attempt_id,charge.provider_message_id,
      charge.input_tokens,charge.output_tokens,charge.cache_write_tokens,charge.cache_read_tokens,
      charge.requests,charge.tool_uses,charge.cost_microdollars,charge.price_version,
      charge.converted_amount,charge.conversion_unit,charge.conversion_version,charged_at)
    RETURNING * INTO STRICT receipt;
  END IF;
  IF tree.lease_until<=clock_timestamp() THEN
    RAISE EXCEPTION 'Expired settlement claim' USING ERRCODE='55000';
  END IF;
  RETURN receipt;
END
$body$;

-- Compute historical faults from the original bound and observed amount.
-- Never clamp an actual charge or compare against a replacement budget.
CREATE FUNCTION agent_charge_breaches(tenant text, attempt uuid)
RETURNS TABLE(budget_id uuid,unit text,bound_amount numeric,actual_amount bigint)
LANGUAGE sql STABLE SECURITY INVOKER AS $body$
  SELECT e.budget_id,e.cap_unit,e.bound_amount,c.actual
  FROM agent_exposure e JOIN agent_usage u USING(organization,attempt_id)
  CROSS JOIN LATERAL (SELECT CASE WHEN e.cap_unit='microdollars' THEN u.cost_microdollars
    WHEN e.cap_unit=u.conversion_unit AND e.conversion_version=u.conversion_version
      THEN u.converted_amount END AS actual) c
  WHERE e.organization=tenant AND e.attempt_id=attempt AND c.actual>e.bound_amount
$body$;
UPDATE agent_schema_version SET version = 60;

--- migration:down
DROP FUNCTION agent_charge_breaches(text,uuid);
DROP FUNCTION agent_settle_charge(text,uuid,uuid,bigint,agent_charge);
UPDATE agent_schema_version SET version = 59;

--- migration:end

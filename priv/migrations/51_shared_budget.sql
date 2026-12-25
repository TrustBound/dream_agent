--- migration:up
CREATE TYPE agent_budget_charge AS (
  budget_id uuid, budget_scope text, cap_amount numeric, cap_unit text,
  spend_mode text, bound_amount numeric, conversion_version text
);

-- The trusted dispatch writer supplies every applicable budget and the
-- verified pricing basis in its fenced transaction. Never dispatch on error.
CREATE FUNCTION agent_admit_budgets(
  tenant text, attempt uuid, worker uuid, claim bigint, catalog text, charges agent_budget_charge[]
) RETURNS void LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  member uuid;
  charge agent_budget_charge;
  terms agent_budgets;
  spent numeric;
  held numeric;
  uncertain boolean;
BEGIN
  IF charges IS NULL OR catalog IS NULL THEN
    RAISE EXCEPTION 'Missing admission evidence' USING ERRCODE='not_null_violation';
  END IF;
  SELECT run_id INTO member FROM agent_billable_attempts
    WHERE (organization,attempt_id)=(tenant,attempt);
  IF NOT FOUND THEN
    RAISE EXCEPTION 'No scoped attempt' USING ERRCODE='foreign_key_violation';
  END IF;
  PERFORM agent_lock_worker(tenant,member,worker,claim);
  FOR charge IN SELECT * FROM unnest(charges) ORDER BY budget_id LOOP
    -- Write the row even when terms are unchanged. A contender with a
    -- pre-existing fixed snapshot must conflict rather than miss exposure.
    UPDATE agent_budgets SET amount=amount
      WHERE (organization,id)=(tenant,charge.budget_id) RETURNING * INTO terms;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'No scoped budget' USING ERRCODE='foreign_key_violation';
    END IF;
    IF (terms.scope,terms.amount,terms.unit,terms.spend_mode) IS DISTINCT FROM
       (charge.budget_scope,charge.cap_amount,charge.cap_unit,charge.spend_mode)
       OR NOT (terms.amount >= 0 AND terms.amount < 'Infinity'::numeric)
       OR (terms.unit <> 'microdollars' AND charge.conversion_version IS NULL) THEN
      RAISE EXCEPTION 'Invalid budget basis' USING ERRCODE='check_violation';
    END IF;

    SELECT coalesce(sum(actual),0), coalesce(sum(outstanding_amount)
        FILTER (WHERE actual IS NULL),0),
      bool_or(cap_unit IS DISTINCT FROM terms.unit OR actual < 0 OR
        (actual IS NULL AND (settled_at IS NOT NULL OR has_receipt OR
          (terms.spend_mode='reservation' AND
           (outstanding_amount IS NULL OR outstanding_amount < 0)))))
    INTO spent,held,uncertain
    FROM (
      SELECT e.cap_unit,e.outstanding_amount,e.settled_at,u.id IS NOT NULL AS has_receipt,
        CASE WHEN terms.unit='microdollars' THEN u.cost_microdollars
             WHEN terms.unit=u.conversion_unit THEN u.converted_amount END AS actual
      FROM agent_exposure e LEFT JOIN agent_usage u USING (organization,attempt_id)
      WHERE (e.organization,e.budget_id)=(tenant,terms.id)
    ) ledger;

    IF uncertain OR (CASE WHEN terms.spend_mode='reported_spend'
      THEN spent >= terms.amount
      ELSE charge.bound_amount IS NULL OR charge.bound_amount < 0 OR
           spent + held + charge.bound_amount > terms.amount END) THEN
      RAISE EXCEPTION 'Budget unavailable' USING ERRCODE='check_violation';
    END IF;
    INSERT INTO agent_exposure(organization,budget_id,attempt_id,bound_amount,
      outstanding_amount,price_version,conversion_version)
    SELECT tenant,terms.id,attempt,bound,bound,catalog,charge.conversion_version
    FROM (SELECT CASE WHEN terms.spend_mode='reservation'
                      THEN charge.bound_amount END AS bound) basis;
  END LOOP;
  PERFORM agent_lock_worker(tenant,member,worker,claim);
END
$body$;
UPDATE agent_schema_version SET version = 51;

--- migration:down
DROP FUNCTION agent_admit_budgets(text,uuid,uuid,bigint,text,agent_budget_charge[]);
DROP TYPE agent_budget_charge;
UPDATE agent_schema_version SET version = 50;

--- migration:end

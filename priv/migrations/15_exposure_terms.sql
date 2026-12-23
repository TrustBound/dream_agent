--- migration:up
-- Version 3 made the mode mandatory on a budget. A current budget cannot
-- establish which terms were in effect when a past attempt was admitted.
-- Keep pre-migration rows distinguishable instead of guessing their terms.
ALTER TABLE agent_exposure
  ADD COLUMN budget_scope text,
  ADD COLUMN cap_amount numeric,
  ADD COLUMN cap_unit text,
  ADD COLUMN spend_mode text;

-- The caller already owns the transaction. Read and lock the exact budget
-- under the caller's grants and row policy. Do not trust a supplied copy.
CREATE FUNCTION agent_capture_exposure_terms() RETURNS trigger
LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  terms agent_budgets;
BEGIN
  SELECT * INTO terms FROM agent_budgets
    WHERE (organization,id) = (NEW.organization,NEW.budget_id) FOR SHARE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'No scoped budget for the attempt' USING ERRCODE = 'foreign_key_violation';
  END IF;
  IF NEW.price_version IS NULL THEN
    RAISE EXCEPTION 'Exposure requires the pricing version' USING ERRCODE = 'not_null_violation';
  END IF;
  IF (NEW.budget_scope IS NOT NULL AND NEW.budget_scope <> terms.scope)
     OR (NEW.cap_amount IS NOT NULL AND NEW.cap_amount <> terms.amount)
     OR (NEW.cap_unit IS NOT NULL AND NEW.cap_unit <> terms.unit)
     OR (NEW.spend_mode IS NOT NULL AND NEW.spend_mode <> terms.spend_mode) THEN
    RAISE EXCEPTION 'Budget terms changed' USING ERRCODE = 'check_violation';
  END IF;
  NEW.budget_scope := terms.scope;
  NEW.cap_amount := terms.amount;
  NEW.cap_unit := terms.unit;
  NEW.spend_mode := terms.spend_mode;
  RETURN NEW;
END
$body$;

CREATE TRIGGER agent_capture_exposure
BEFORE INSERT ON agent_exposure
FOR EACH ROW EXECUTE FUNCTION agent_capture_exposure_terms();

-- Reconciliation changes outstanding exposure and settlement time, leaving
-- the original bound, price, conversion and scoped budget definition intact.
CREATE TRIGGER agent_keep_exposure_basis
BEFORE UPDATE ON agent_exposure FOR EACH ROW
WHEN (
  (OLD.organization,OLD.budget_id,OLD.attempt_id,OLD.bound_amount,
   OLD.price_version,OLD.conversion_version,OLD.budget_scope,
   OLD.cap_amount,OLD.cap_unit,OLD.spend_mode)
  IS DISTINCT FROM
  (NEW.organization,NEW.budget_id,NEW.attempt_id,NEW.bound_amount,
   NEW.price_version,NEW.conversion_version,NEW.budget_scope,
   NEW.cap_amount,NEW.cap_unit,NEW.spend_mode)
)
EXECUTE FUNCTION agent_preserve_fact();

UPDATE agent_schema_version SET version = 15;

--- migration:down
DROP TRIGGER agent_keep_exposure_basis ON agent_exposure;
DROP TRIGGER agent_capture_exposure ON agent_exposure;
DROP FUNCTION agent_capture_exposure_terms();
ALTER TABLE agent_exposure
  DROP COLUMN spend_mode,
  DROP COLUMN cap_unit,
  DROP COLUMN cap_amount,
  DROP COLUMN budget_scope;
UPDATE agent_schema_version SET version = 14;

--- migration:end

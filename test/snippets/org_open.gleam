import dream_access.{type Actor}
import dream_agent/accounting.{
  type OrganizationControls, type OrganizationLedger, type OrganizationPolicy,
  create_organization_ledger, load_organization_controls,
}
import dream_agent/error.{type AgentError}
import dream_agent/identity.{type RunId}
import dream_agent/limit.{type ResolvedControls}
import dream_errors.{type Error}
import dream_uuid.{type Uuid}

pub fn new_account(actor: Actor) -> OrganizationLedger {
  create_organization_ledger(by: actor)
}

pub fn check_scope(
  root: RunId,
  policy: OrganizationPolicy(services),
  controls: ResolvedControls(Uuid),
  actor: Actor,
) -> Result(OrganizationControls, Error(AgentError)) {
  load_organization_controls(root, policy, using: controls, by: actor)
}

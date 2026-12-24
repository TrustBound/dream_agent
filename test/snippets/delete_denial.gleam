import dream_access.{type Principal}
import dream_agent/authorization.{type ManagedResult}
import dream_agent/error.{type AgentError}
import dream_agent/identity.{type RuleId}
import dream_agent/rule.{type OrganizationRules, delete_rule}
import dream_errors.{type Error}

pub fn delete_denial(
  id: RuleId,
  source: OrganizationRules(transaction),
  by person: Principal,
) -> Result(ManagedResult(Nil), Error(AgentError)) {
  delete_rule(id, source, by: person)
}

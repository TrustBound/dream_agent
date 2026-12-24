import dream_access.{type Principal, deny, permission, role, rules}
import dream_agent/access.{Operate}
import dream_agent/authorization.{type ManagedResult}
import dream_agent/error.{type AgentError}
import dream_agent/identity.{type RuleId}
import dream_agent/rule.{type OrganizationRules, Rule, save_rule}
import dream_errors.{type Error}

pub fn save_denial(
  id: RuleId,
  source: OrganizationRules(transaction),
  by person: Principal,
) -> Result(ManagedResult(Nil), Error(AgentError)) {
  let entries = rules() |> deny(role("editor"), to: permission(Operate))
  save_rule(Rule(id, entries), source, by: person)
}

import dream_agent/authorization.{type ManagedAuthority}
import dream_agent/error.{type AgentError}
import dream_agent/rule.{
  type RuleCatalog, type RuleStore, load_rule_authority, organization_rules,
}
import dream_errors.{type Error}

pub fn current_rules(
  authority: ManagedAuthority,
  store: RuleStore(transaction),
  using catalog: RuleCatalog,
) -> Result(ManagedAuthority, Error(AgentError)) {
  let source = organization_rules(catalog, stored_in: store)
  load_rule_authority(authority, source)
}

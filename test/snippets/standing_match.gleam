import dream_agent/authorization.{type ToolDecision}
import dream_agent/decision.{
  type StandingCheck, type StandingRuleId, match_standing_rule,
}
import dream_agent/error.{type AgentError}
import dream_errors.{type Error}

pub fn check_grant(
  current: ToolDecision,
  id: StandingRuleId,
  check: StandingCheck(transaction),
) -> Result(Bool, Error(AgentError)) {
  match_standing_rule(current, id, check)
}

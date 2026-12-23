import dream_agent/agent.{type Agent, compact, get_compactions}
import dream_agent/compaction.{
  type TokenCounter, add_protected_tool, apply_compactions,
  create_result_compaction, validate_compactions,
}
import dream_agent/error.{type AgentError}
import dream_agent/history.{type History}
import dream_agent/message.{type Message}
import dream_errors.{type Error}
import gleam/result.{try}

pub fn smaller_input(
  history: History,
  agent: Agent(services, input, output),
  threshold: Int,
  recent: Int,
  protected_tool: String,
  measure: TokenCounter,
) -> Result(List(Message), Error(AgentError)) {
  let rule =
    create_result_compaction(when_over_tokens: threshold, keep_recent: recent)
    |> add_protected_tool(protected_tool)
  let rules = agent |> compact(rule) |> get_compactions
  use Nil <- try(validate_compactions(rules))
  apply_compactions(history, rules, count_tokens: measure)
}

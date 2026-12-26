import dream_agent/error.{type AgentError}
import dream_agent/workflow.{type ScriptBudget, run_script}
import dream_errors.{type Error}
import gleam/dynamic/decode.{int, list}
import gleam/option.{None}

pub fn read_values(
  source: String,
  budget: ScriptBudget,
) -> Result(List(Int), Error(AgentError)) {
  run_script(source, budget:, decoder: list(int), evidence: None)
}

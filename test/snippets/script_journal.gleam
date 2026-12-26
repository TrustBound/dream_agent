import dream_agent/error.{type AgentError}
import dream_agent/workflow.{
  type ScriptBudget, type ScriptJournal, run_script_with_journal,
}
import dream_errors.{type Error}
import gleam/dynamic/decode.{list, string}
import gleam/option.{None}

pub fn read_report(
  source: String,
  journal: ScriptJournal(services),
  budget: ScriptBudget,
) -> Result(List(String), Error(AgentError)) {
  run_script_with_journal(
    source,
    key: "report",
    journal:,
    budget:,
    decoder: list(string),
    evidence: None,
  )
}

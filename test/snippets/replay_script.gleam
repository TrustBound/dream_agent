import dream_agent/error.{type AgentError}
import dream_agent/subagent.{type Parent}
import dream_agent/workflow.{
  type ScriptBudget, type ScriptDefinition, type ScriptHistory,
  type ScriptJournal, type StepKey, run_script_replay,
}
import dream_errors.{type Error}
import gleam/dynamic/decode.{list, string}
import gleam/option.{None}

pub fn resume_report(
  definition: ScriptDefinition,
  load: fn(Parent, StepKey) -> Result(ScriptHistory, Error(AgentError)),
  journal: ScriptJournal(services),
  budget: ScriptBudget,
) -> Result(List(String), Error(AgentError)) {
  run_script_replay(
    definition,
    key: "report",
    load:,
    journal:,
    budget:,
    decoder: list(string),
    evidence: None,
  )
}

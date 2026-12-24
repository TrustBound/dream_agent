import dream_agent/error.{type AgentError}
import dream_agent/subagent.{
  type BackgroundStore, type Delivery, type Parent, type ReportTrigger,
  apply_report, save_helper_wait,
}
import dream_errors.{type Error}
import gleam/option.{type Option}

pub fn park_if_idle(
  parent: Parent,
  commands: BackgroundStore(store),
) -> Result(Parent, Error(AgentError)) {
  save_helper_wait(parent, commands)
}

pub fn take_report(
  parent: Parent,
  commands: BackgroundStore(store),
  trigger: ReportTrigger,
) -> Result(Option(Delivery), Error(AgentError)) {
  apply_report(parent, commands, trigger:)
}

import dream_access.{type Principal}
import dream_agent/error.{type AgentError}
import dream_agent/execution.{type Run, type RunStore, load_run}
import dream_agent/identity.{type RunId}
import dream_errors.{type Error}
import gleam/option.{type Option}

pub fn read_run(
  id: RunId,
  commands: RunStore(store, services, input, output),
  by person: Principal,
) -> Result(Option(Run), Error(AgentError)) {
  load_run(id, commands, by: person)
}

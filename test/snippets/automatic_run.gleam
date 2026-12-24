import dream_access.{type Principal}
import dream_agent/error.{type AgentError}
import dream_agent/execution.{type RunRequest, type RunStore, start_run}
import dream_agent/identity.{type RunId}
import dream_errors.{type Error}

pub fn automatic_run(
  request: RunRequest(services, input, output),
  commands: RunStore(store, services, input, output),
  by person: Principal,
) -> Result(RunId, Error(AgentError)) {
  start_run(request, commands, by: person)
}

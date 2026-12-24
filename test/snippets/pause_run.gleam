import dream_access.{type Principal}
import dream_agent/error.{type AgentError}
import dream_agent/execution.{
  type Run, type RunRequest, type RunStore, run_agent,
}
import dream_errors.{type Error}

pub fn pause_run(
  request: RunRequest(services, input, output),
  commands: RunStore(store, services, input, output),
  by person: Principal,
) -> Result(Run, Error(AgentError)) {
  run_agent(request, commands, by: person)
}

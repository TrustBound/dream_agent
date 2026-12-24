import dream_agent/error.{type AgentError}
import dream_agent/sandbox.{
  type Request, type Sandbox, type Scope, type Session, run_operation,
  start_session, stop_session,
}
import dream_errors.{type Error}

pub fn open_workspace(
  sandbox: Sandbox(settings, resource, operation, output),
  scope: Scope,
) -> Result(Session(operation, output), Error(AgentError)) {
  start_session(sandbox, scope:)
}

pub fn perform_work(
  session: Session(operation, output),
  request: Request(operation),
) -> Result(output, Error(AgentError)) {
  run_operation(session, request)
}

pub fn close_workspace(
  session: Session(operation, output),
) -> Result(Nil, Error(AgentError)) {
  stop_session(session)
}

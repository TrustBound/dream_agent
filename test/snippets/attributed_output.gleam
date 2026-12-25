import dream_access.{type Actor}
import dream_agent/disclosure.{
  type Attributed, type DelegatedWriter, create_attributed_output,
  create_delegated_writer,
}
import dream_agent/error.{type AgentError}
import dream_agent/execution.{type PublicationWriter}
import dream_errors.{type Error}

pub fn project_reply(
  checked: value,
  actor: Actor,
) -> Result(Attributed(value), Error(AgentError)) {
  create_attributed_output(checked, by: actor)
}

pub fn attributed_writer(
  store: DelegatedWriter(connection),
) -> PublicationWriter(DelegatedWriter(connection)) {
  create_delegated_writer(store)
}

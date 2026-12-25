import dream_agent/error.{type AgentError}
import dream_agent/oauth.{
  type Binding, type Pending, type SignInAdapter, handle_callback,
}
import dream_errors.{type Error}

pub fn finish_sign_in(
  pending: Pending,
  adapter: SignInAdapter(proof, receipt),
  connection: Binding,
  query: String,
) -> Result(receipt, Error(AgentError)) {
  handle_callback(pending, adapter, current: connection, query:)
}

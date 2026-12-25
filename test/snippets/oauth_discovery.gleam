import dream_agent/error.{type AgentError}
import dream_agent/oauth.{
  type Binding, type Discovery, type Pending, load_sign_in,
}
import dream_errors.{type Error}

pub fn discover_sign_in(
  binding: Binding,
  discovery: Discovery(services),
) -> Result(Pending, Error(AgentError)) {
  load_sign_in(binding, discovery)
}

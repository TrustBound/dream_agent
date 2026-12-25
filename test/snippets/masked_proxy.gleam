import dream_agent/egress.{
  type Destination, type MaskedRoute, type Reply, create_masked_transport,
  create_proxy, run_request,
}
import dream_agent/error.{type AgentError}
import dream_agent/failure.{type SandboxFailure}
import dream_agent/sandbox.{type Scope}
import dream_errors.{type Error}

pub fn masked_proxy(
  scope: Scope,
  hosts: List(String),
  request: String,
  prepare: fn(Scope, String) ->
    Result(Destination(MaskedRoute(route)), SandboxFailure),
) -> Result(Reply(String, String), Error(AgentError)) {
  let transport = create_masked_transport(prepare)
  let proxy = create_proxy(scope, domains: hosts, transport:)
  run_request(proxy, request)
}

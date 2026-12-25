import dream_agent/egress.{type Reply, type Transport, create_proxy, run_request}
import dream_agent/error.{type AgentError}
import dream_agent/sandbox.{type Scope}
import dream_errors.{type Error}

pub fn proxy_request(
  scope: Scope,
  hosts: List(String),
  transport: Transport(request, route, output),
  request: request,
) -> Result(Reply(request, output), Error(AgentError)) {
  let proxy = create_proxy(scope, domains: hosts, transport:)
  run_request(proxy, request)
}

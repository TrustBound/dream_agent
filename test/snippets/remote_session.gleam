import dream_agent/sandbox.{
  type RemoteTransport, type Scope, remote_sandbox, start_session,
}

pub fn connect_workspace(
  transport: RemoteTransport(policy, operation, output),
  restrictions: policy,
  scope: Scope,
  url: String,
  api_key: String,
) {
  remote_sandbox(
    transport,
    restrictions: restrictions,
    url: url,
    api_key: api_key,
  )
  |> start_session(scope: scope)
}

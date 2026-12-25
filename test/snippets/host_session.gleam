import dream_agent/failure.{type SandboxFailure}
import dream_agent/sandbox.{
  type HostProfile, type HostSystem, type JobTransport, type Scope, os_sandbox,
  start_session,
}

pub fn start_host(
  engine: JobTransport(port, HostProfile(controls), operation, output),
  port: port,
  identify: fn(port) -> Result(HostSystem, SandboxFailure),
  workspace: String,
  writable: List(String),
  controls: controls,
  scope: Scope,
) {
  os_sandbox(engine, port, identify:, workspace:, writable:, controls:)
  |> start_session(scope: scope)
}

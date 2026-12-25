import dream_agent/sandbox.{
  type ContainerProfile, type JobTransport, type Mount, type Scope,
  container_sandbox, start_session,
}

pub fn start_container(
  engine: JobTransport(port, ContainerProfile(controls), operation, output),
  port: port,
  image: String,
  mounts: List(Mount),
  controls: controls,
  scope: Scope,
) {
  container_sandbox(
    engine,
    port,
    image: image,
    mounts: mounts,
    controls: controls,
  )
  |> start_session(scope: scope)
}

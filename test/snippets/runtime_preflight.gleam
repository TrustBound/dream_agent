import dream_agent/config.{type Config, type Registry}
import dream_agent/error.{type AgentError}
import dream_agent/runtime.{
  type IdlePolicy, type Isolation, type RegistryShutdown, type RestartPolicy,
  RuntimeConfig, validate_runtime,
}
import dream_errors.{type Error}

pub fn runtime_preflight(
  agents: Config(services),
  services: services,
  load_schema_version: fn(services) -> Result(Int, Error(AgentError)),
  run_isolation_probe: fn(services) -> Result(Isolation, Error(AgentError)),
  restart: RestartPolicy,
  registry_shutdown: RegistryShutdown,
  idle: IdlePolicy,
) -> Result(Registry(services), Error(AgentError)) {
  RuntimeConfig(
    agents:,
    services:,
    load_schema_version:,
    run_isolation_probe:,
    restart:,
    registry_shutdown:,
    idle:,
  )
  |> validate_runtime
}

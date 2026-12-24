import dream_agent/config.{type Registry}
import dream_agent/runtime.{type Runtime, get_registry}

pub fn runtime_snapshot(runtime: Runtime(services)) -> Registry(services) {
  get_registry(runtime)
}

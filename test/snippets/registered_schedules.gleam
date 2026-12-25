import dream_agent/config.{type Config, get_schedules, validate_config}
import gleam/list.{map}
import gleam/result

pub fn get_names(config: Config(services)) {
  use registry <- result.map(validate_config(config))
  map(get_schedules(registry), fn(plan) { plan.name })
}

import dream_agent/config.{
  create_config, create_controls, require_controls, set_budget, set_defaults,
  set_limits, validate_config,
}
import dream_agent/error.{type AgentError}
import dream_agent/limit.{
  type Budget, type InheritedBudget, type Limits, type ResolvedControls,
}
import dream_errors.{type Error}
import gleam/result.{try}

pub fn managed_controls(
  tree: Budget,
  defaults defaults: Limits,
  overrides run: Limits,
  inherited inherited: List(InheritedBudget(identity)),
) -> Result(ResolvedControls(identity), Error(AgentError)) {
  let settings = create_controls() |> set_limits(defaults) |> set_budget(tree)
  use registry <- try(
    create_config() |> set_defaults(settings) |> validate_config,
  )
  create_controls() |> set_limits(run) |> require_controls(registry, inherited:)
}

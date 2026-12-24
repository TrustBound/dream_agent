import dream_agent/hook.{type BeforeModel, type HookOutcome, run_before_model}
import dream_agent/provider.{type ModelRequest}

pub fn check_before_model(
  subject: ModelRequest,
  check: fn(ModelRequest, services) -> BeforeModel,
  services: services,
) -> HookOutcome(ModelRequest) {
  run_before_model(subject, check, services:)
}

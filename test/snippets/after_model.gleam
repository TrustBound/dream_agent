import dream_agent/hook.{type AfterModel, type HookOutcome, run_after_model}
import dream_agent/provider.{type ModelResponse}

pub fn check_after_model(
  subject: ModelResponse,
  check: fn(ModelResponse, services) -> AfterModel,
  services: services,
) -> HookOutcome(ModelResponse) {
  run_after_model(subject, check, services:)
}

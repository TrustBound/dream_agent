import dream_agent/failure.{type ProviderFailure}
import dream_agent/gate.{apply_observation}
import dream_agent/provider.{type ModelResponse, type RateReport}

pub fn observed_response(
  response: Result(ModelResponse, ProviderFailure),
  report: RateReport,
) -> Result(ModelResponse, ProviderFailure) {
  apply_observation(response, report)
}

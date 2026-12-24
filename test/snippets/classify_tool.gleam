import dream_agent/authorization.{
  type Classification, type ModelReview, type ToolDecision, run_model_review,
}
import dream_agent/error.{type AgentError}
import dream_agent/hook.{type ToolRequest}
import dream_agent/provider.{type Model}
import dream_errors.{type Error}

pub fn classify_tool(
  review: ModelReview,
  service: context,
  classify: fn(Model, ToolRequest, context) ->
    Result(Classification, Error(AgentError)),
) -> ToolDecision {
  run_model_review(review, service, using: classify)
}

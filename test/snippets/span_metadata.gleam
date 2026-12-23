import dream_agent/identity.{type RunId}
import dream_agent/money.{type Microdollars}
import dream_agent/provider.{type Model}
import dream_agent/trace.{
  type SpanDescription, ModelCall, build_span, set_cost, set_run, set_usage,
}
import dream_agent/usage.{type Usage}

pub fn span_metadata(
  model: Model,
  run: RunId,
  usage: Usage,
  cost: Microdollars,
) -> SpanDescription {
  build_span(ModelCall(model))
  |> set_run(run, path: "research")
  |> set_usage(usage)
  |> set_cost(cost)
}

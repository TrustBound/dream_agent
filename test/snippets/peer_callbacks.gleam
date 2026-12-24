import dream_agent/error.{type AgentError}
import dream_agent/mcp.{
  type RootRequest, type Sampling, type SamplingRequest, type SamplingResult,
  run_roots, run_sampling,
}
import dream_agent/sandbox.{type Request, type Session}
import dream_errors.{type Error}

pub fn share_paths(
  request: RootRequest,
  sandbox: Session(operation, List(String)),
  selection: Request(operation),
) -> Result(Nil, Error(AgentError)) {
  run_roots(request, sandbox, selection)
}

pub fn sample_model(
  request: SamplingRequest,
  policy: Sampling(turn, budget),
) -> Result(SamplingResult(budget), Error(AgentError)) {
  run_sampling(request, policy)
}

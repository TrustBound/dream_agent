import dream_agent/turn.{
  type StepPosition, type StepRequest, get_request_position,
}

pub fn step_position(request: StepRequest(work, answer)) -> StepPosition {
  get_request_position(request)
}

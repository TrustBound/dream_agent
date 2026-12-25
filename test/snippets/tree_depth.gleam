import dream_agent/limit.{
  type Limits, type Shape, RootOnly, get_max_depth, set_max_depth,
}

pub fn lead_only(limits: Limits) -> Limits {
  set_max_depth(limits, RootOnly)
}

pub fn stored_depth(shape: Shape) -> Int {
  get_max_depth(shape.depth)
}

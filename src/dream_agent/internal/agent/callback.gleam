//// Preserve callback exceptions for the typed boundary handling each failure.

import gleam/dynamic.{type Dynamic}

@external(erlang, "dream_agent_hook_ffi", "run")
pub fn run_guarded(
  handler: fn(a, b) -> c,
  request: a,
  transport: b,
) -> Result(c, Dynamic)

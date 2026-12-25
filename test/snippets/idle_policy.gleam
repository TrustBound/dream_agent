import dream_agent/runtime.{type IdlePolicy, type Runtime, get_idle_policy}

pub fn idle_policy(runtime: Runtime(services)) -> IdlePolicy {
  get_idle_policy(runtime)
}

import dream_agent/runtime.{type RuntimeName, build_runtime_child}
import gleam/otp/static_supervisor.{type Supervisor}
import gleam/otp/supervision.{type ChildSpecification, type Restart}

pub fn hosted_runtime(
  name: RuntimeName(services),
  restart: Restart,
) -> ChildSpecification(Supervisor) {
  build_runtime_child(name, restart:)
}

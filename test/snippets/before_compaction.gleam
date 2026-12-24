import dream_agent/hook.{
  type BeforeCompaction, type HookOutcome, run_before_compaction,
}
import dream_agent/message.{type Message}

pub fn check_before_compaction(
  subject: List(Message),
  check: fn(List(Message), services) -> BeforeCompaction,
  services: services,
) -> HookOutcome(BeforeCompaction) {
  run_before_compaction(subject, check, services:)
}

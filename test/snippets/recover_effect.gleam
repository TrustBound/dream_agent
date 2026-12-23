import dream_agent/replay.{
  type Access, type Binding, type Effect, type Evidence, type Replay,
  PendingEffect, build_replay,
}

pub fn recover_effect(
  effect: Effect,
  evidence: Evidence(output),
  pinned binding: Binding,
  under access: Access,
) -> Replay(output) {
  build_replay(PendingEffect(effect, evidence), pinned: binding, under: access)
}

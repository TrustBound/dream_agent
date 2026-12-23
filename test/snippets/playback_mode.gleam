import dream_agent/recorder.{type Mode, MessagesAndTools, Playback}

pub fn playback_mode() -> Mode {
  Playback(MessagesAndTools)
}
